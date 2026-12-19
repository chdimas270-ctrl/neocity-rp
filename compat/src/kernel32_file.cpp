// kernel32 file system: CreateFile/ReadFile/WriteFile (overlapped requests complete synchronously),
// attributes, directories, find-first/next, and the narrow/wide path entry points.
#include "kobject.h"
#include "paths.h"
#include "utf.h"

#include <copyfile.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <string>
#include <vector>

namespace compat {

DWORD ErrorFromErrno(int e)
{
	switch (e)
	{
	case 0: return ERROR_SUCCESS;
	case ENOENT: return ERROR_FILE_NOT_FOUND;
	case ENOTDIR: return ERROR_PATH_NOT_FOUND;
	case EACCES: case EPERM: case EISDIR: case EROFS: return ERROR_ACCESS_DENIED;
	case EEXIST: return ERROR_ALREADY_EXISTS;
	case ENOSPC: return ERROR_DISK_FULL;
	case EMFILE: case ENFILE: return ERROR_TOO_MANY_OPEN_FILES;
	case EBADF: return ERROR_INVALID_HANDLE;
	case ENOMEM: return ERROR_NOT_ENOUGH_MEMORY;
	case EINVAL: return ERROR_INVALID_PARAMETER;
	case ENOTEMPTY: return ERROR_DIR_NOT_EMPTY;
	case ENAMETOOLONG: return ERROR_FILENAME_EXCED_RANGE;
	case EBUSY: return ERROR_BUSY;
	default: return ERROR_GEN_FAILURE;
	}
}
static void SetErrno(int e) { SetLastError(ErrorFromErrno(e)); }

// ENOENT for a path whose directory doesn't exist is ERROR_PATH_NOT_FOUND on Windows.
static void SetOpenError(int e, const std::string &path)
{
	if (e == ENOENT)
	{
		size_t slash = path.rfind('/');
		if (slash != std::string::npos && slash > 0)
		{
			struct stat st;
			if (stat(path.substr(0, slash).c_str(), &st) != 0) { SetLastError(ERROR_PATH_NOT_FOUND); return; }
		}
	}
	SetErrno(e);
}

// 100 ns ticks since 1601-01-01
static const uint64_t kEpochDelta = 11644473600ull;
static FILETIME ToFileTime(const struct timespec &ts)
{
	uint64_t t = ((uint64_t)ts.tv_sec + kEpochDelta) * 10000000ull + (uint64_t)ts.tv_nsec / 100;
	FILETIME ft = { (DWORD)t, (DWORD)(t >> 32) };
	return ft;
}
static struct timespec FromFileTime(const FILETIME &ft)
{
	uint64_t t = ((uint64_t)ft.dwHighDateTime << 32) | ft.dwLowDateTime;
	struct timespec ts;
	ts.tv_sec = (time_t)(t / 10000000ull) - (time_t)kEpochDelta;
	ts.tv_nsec = (long)(t % 10000000ull) * 100;
	return ts;
}

static DWORD AttributesFromStat(const struct stat &st, const char *name)
{
	DWORD a = 0;
	if (S_ISDIR(st.st_mode)) a |= FILE_ATTRIBUTE_DIRECTORY;
	if (!(st.st_mode & S_IWUSR)) a |= FILE_ATTRIBUTE_READONLY;
	const char *base = name ? strrchr(name, '/') : nullptr;
	base = base ? base + 1 : name;
	if (base && base[0] == '.' && base[1] && strcmp(base, "..")) a |= FILE_ATTRIBUTE_HIDDEN;
	return a ? a : FILE_ATTRIBUTE_NORMAL;
}

struct KFile : KObject
{
	int fd = -1;
	std::string path;
	bool deleteOnClose = false;
	KFile() : KObject(KType::File) {}
	~KFile() override
	{
		if (fd >= 0) close(fd);
		if (deleteOnClose) unlink(path.c_str());
	}
};

struct KFind : KObject
{
	std::string dir;				// mapped directory, "" for the current one
	std::string pattern;			// last component
	DIR *d = nullptr;
	bool literal = false;			// no wildcards: a single stat'ed result
	bool literalDone = false;
	KFind() : KObject(KType::Find) {}
	~KFind() override { if (d) closedir(d); }
};

static KFile *FileFromHandle(HANDLE h)
{
	// GetStdHandle returns small pseudo handles for the standard streams
	static KFile *std_[3];
	if (h == (HANDLE)(LONG_PTR)-10 || h == (HANDLE)(LONG_PTR)-11 || h == (HANDLE)(LONG_PTR)-12)
	{
		int i = (int)(-(LONG_PTR)h) - 10;
		if (!std_[i]) { std_[i] = new KFile(); std_[i]->fd = i; }
		return std_[i];
	}
	return Get<KFile>(h, KType::File);
}

static HANDLE Open(const std::string &path, DWORD access, DWORD disposition, DWORD flags)
{
	int oflag = O_CLOEXEC;
	const DWORD writeBits = GENERIC_WRITE | GENERIC_ALL | FILE_WRITE_DATA | FILE_APPEND_DATA;
	const DWORD readBits = GENERIC_READ | GENERIC_ALL | FILE_READ_DATA | GENERIC_EXECUTE;
	bool wantWrite = (access & writeBits) != 0;
	bool wantRead = (access & readBits) != 0 || !wantWrite;
	oflag |= wantWrite ? (wantRead ? O_RDWR : O_WRONLY) : O_RDONLY;
	if ((access & FILE_APPEND_DATA) && !(access & (GENERIC_WRITE | FILE_WRITE_DATA))) oflag |= O_APPEND;

	struct stat st;
	bool existed = stat(path.c_str(), &st) == 0;
	switch (disposition)
	{
	case CREATE_NEW: oflag |= O_CREAT | O_EXCL; break;
	case CREATE_ALWAYS: oflag |= O_CREAT | O_TRUNC; break;
	case OPEN_EXISTING: break;
	case OPEN_ALWAYS: oflag |= O_CREAT; break;
	case TRUNCATE_EXISTING: oflag |= O_TRUNC; break;
	default: SetLastError(ERROR_INVALID_PARAMETER); return INVALID_HANDLE_VALUE;
	}
	if (existed && S_ISDIR(st.st_mode))
	{
		if (!(flags & FILE_FLAG_BACKUP_SEMANTICS)) { SetLastError(ERROR_ACCESS_DENIED); return INVALID_HANDLE_VALUE; }
		oflag = O_RDONLY | O_CLOEXEC;
	}
	int fd = open(path.c_str(), oflag, 0644);
	if (fd < 0) { SetOpenError(errno, path); return INVALID_HANDLE_VALUE; }

	KFile *f = new KFile();
	f->fd = fd;
	f->path = path;
	f->deleteOnClose = (flags & FILE_FLAG_DELETE_ON_CLOSE) != 0;
	SetLastError(existed && (disposition == CREATE_ALWAYS || disposition == OPEN_ALWAYS) ? ERROR_ALREADY_EXISTS : ERROR_SUCCESS);
	return MakeHandle(f);
}

static void Complete(LPOVERLAPPED ov, DWORD status, DWORD bytes)
{
	ov->Internal = status;
	ov->InternalHigh = bytes;
	if (ov->hEvent) SetEvent(ov->hEvent);
}

static uint64_t OvOffset(LPOVERLAPPED ov) { return ((uint64_t)ov->OffsetHigh << 32) | ov->Offset; }

// ---------------------------------------------------------------- find
static bool HasWildcards(const std::string &s) { return s.find_first_of("*?") != std::string::npos; }

static bool NextMatch(KFind *f, std::string &name, struct stat &st)
{
	if (f->literal)
	{
		if (f->literalDone) return false;
		f->literalDone = true;
		std::string full = f->dir.empty() ? f->pattern : f->dir + "/" + f->pattern;
		if (stat(full.c_str(), &st) != 0) return false;
		name = f->pattern;
		return true;
	}
	// Windows: "*.*" matches every name, "*" too; matching ignores case
	bool all = f->pattern == "*" || f->pattern == "*.*";
	while (struct dirent *e = readdir(f->d))
	{
		if (!all && fnmatch(f->pattern.c_str(), e->d_name, FNM_CASEFOLD) != 0) continue;
		std::string full = f->dir.empty() ? std::string(e->d_name) : f->dir + "/" + e->d_name;
		if (stat(full.c_str(), &st) != 0) continue;
		name = e->d_name;
		return true;
	}
	return false;
}

template <class FIND>
static void FillFind(FIND *out, const std::string &name, const struct stat &st, const std::string &full)
{
	memset(out, 0, sizeof(*out));
	out->dwFileAttributes = AttributesFromStat(st, full.c_str());
	out->ftCreationTime = ToFileTime(st.st_birthtimespec);
	out->ftLastAccessTime = ToFileTime(st.st_atimespec);
	out->ftLastWriteTime = ToFileTime(st.st_mtimespec);
	uint64_t size = S_ISDIR(st.st_mode) ? 0 : (uint64_t)st.st_size;
	out->nFileSizeHigh = (DWORD)(size >> 32);
	out->nFileSizeLow = (DWORD)size;
}
static void FillName(WIN32_FIND_DATAA *out, const std::string &name)
{
	strlcpy(out->cFileName, name.c_str(), sizeof(out->cFileName));
}
static void FillName(WIN32_FIND_DATAW *out, const std::string &name)
{
	std::u16string w = to_utf16(name.c_str());
	size_t n = w.size() < MAX_PATH - 1 ? w.size() : MAX_PATH - 1;
	memcpy(out->cFileName, w.data(), n * sizeof(char16_t));
	out->cFileName[n] = 0;
}

template <class FIND>
static HANDLE FindFirst(const std::string &mapped, FIND *data)
{
	KFind *f = new KFind();
	size_t slash = mapped.rfind('/');
	if (slash == std::string::npos) f->pattern = mapped;
	else { f->dir = mapped.substr(0, slash); if (f->dir.empty()) f->dir = "/"; f->pattern = mapped.substr(slash + 1); }
	f->literal = !HasWildcards(f->pattern);
	if (!f->literal)
	{
		f->d = opendir(f->dir.empty() ? "." : f->dir.c_str());
		if (!f->d) { SetOpenError(errno, f->dir); Release(f); return INVALID_HANDLE_VALUE; }
	}
	std::string name; struct stat st;
	if (!NextMatch(f, name, st)) { Release(f); SetLastError(ERROR_FILE_NOT_FOUND); return INVALID_HANDLE_VALUE; }
	FillFind(data, name, st, f->dir + "/" + name);
	FillName(data, name);
	return MakeHandle(f);
}

template <class FIND>
static BOOL FindNext(HANDLE h, FIND *data)
{
	KFind *f = Get<KFind>(h, KType::Find);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	std::string name; struct stat st;
	if (!NextMatch(f, name, st)) { SetLastError(ERROR_NO_MORE_FILES); return FALSE; }
	FillFind(data, name, st, f->dir + "/" + name);
	FillName(data, name);
	return TRUE;
}

static BOOL AttributesEx(const std::string &path, LPVOID info)
{
	struct stat st;
	if (stat(path.c_str(), &st) != 0) { SetOpenError(errno, path); return FALSE; }
	WIN32_FILE_ATTRIBUTE_DATA *d = (WIN32_FILE_ATTRIBUTE_DATA *)info;
	d->dwFileAttributes = AttributesFromStat(st, path.c_str());
	d->ftCreationTime = ToFileTime(st.st_birthtimespec);
	d->ftLastAccessTime = ToFileTime(st.st_atimespec);
	d->ftLastWriteTime = ToFileTime(st.st_mtimespec);
	uint64_t size = S_ISDIR(st.st_mode) ? 0 : (uint64_t)st.st_size;
	d->nFileSizeHigh = (DWORD)(size >> 32);
	d->nFileSizeLow = (DWORD)size;
	return TRUE;
}

static DWORD Attributes(const std::string &path)
{
	struct stat st;
	if (stat(path.c_str(), &st) != 0) { SetOpenError(errno, path); return INVALID_FILE_ATTRIBUTES; }
	return AttributesFromStat(st, path.c_str());
}

static BOOL Move(const std::string &from, const std::string &to, DWORD flags)
{
	struct stat st;
	if (!(flags & MOVEFILE_REPLACE_EXISTING) && stat(to.c_str(), &st) == 0) { SetLastError(ERROR_ALREADY_EXISTS); return FALSE; }
	if (rename(from.c_str(), to.c_str()) == 0) return TRUE;
	if (errno == EXDEV && (flags & MOVEFILE_COPY_ALLOWED))
	{
		if (copyfile(from.c_str(), to.c_str(), NULL, COPYFILE_ALL) == 0 && unlink(from.c_str()) == 0) return TRUE;
	}
	SetErrno(errno);
	return FALSE;
}

static BOOL Copy(const std::string &from, const std::string &to, BOOL failIfExists)
{
	struct stat st;
	if (failIfExists && stat(to.c_str(), &st) == 0) { SetLastError(ERROR_FILE_EXISTS); return FALSE; }
	if (copyfile(from.c_str(), to.c_str(), NULL, COPYFILE_ALL) == 0) return TRUE;
	SetOpenError(errno, from);
	return FALSE;
}

static BOOL MakeDir(const std::string &path)
{
	if (mkdir(path.c_str(), 0755) == 0) return TRUE;
	SetOpenError(errno, path);
	return FALSE;
}

// Narrow API strings are UTF-8 here (the game's narrow file names are UTF-8 on PC too, via FixNameW).
static std::string M(LPCSTR s) { return MapPath(s); }
static std::string M(LPCWSTR s) { return MapPath(s); }

template <class CH>
static DWORD CopyOut(const std::string &s, CH *buf, DWORD size);
template <> DWORD CopyOut<char>(const std::string &s, char *buf, DWORD size)
{
	if (size <= s.size()) return (DWORD)s.size() + 1;
	memcpy(buf, s.c_str(), s.size() + 1);
	return (DWORD)s.size();
}
template <> DWORD CopyOut<wchar_t>(const std::string &s, wchar_t *buf, DWORD size)
{
	std::u16string w = to_utf16(s.c_str());
	if (size <= w.size()) return (DWORD)w.size() + 1;
	memcpy(buf, w.data(), w.size() * sizeof(wchar_t));
	buf[w.size()] = 0;
	return (DWORD)w.size();
}

static std::string FullPath(const std::string &p)
{
	std::string in = p;
	if (in.empty() || in[0] != '/')
	{
		char cwd[PATH_MAX];
		in = std::string(getcwd(cwd, sizeof(cwd)) ? cwd : ".") + "/" + in;
	}
	std::vector<std::string> parts;
	size_t i = 0;
	while (i <= in.size())
	{
		size_t j = in.find('/', i);
		if (j == std::string::npos) j = in.size();
		std::string c = in.substr(i, j - i);
		if (c == "..") { if (!parts.empty()) parts.pop_back(); }
		else if (!c.empty() && c != ".") parts.push_back(c);
		i = j + 1;
	}
	std::string out;
	for (auto &c : parts) out += "/" + c;
	if (out.empty()) out = "/";
	if (in.size() > 1 && in.back() == '/' && out != "/") out += "/";
	return out;
}
template <class CH>
static DWORD FullPathName(const std::string &p, DWORD size, CH *buf, CH **filePart)
{
	std::string full = FullPath(p);
	DWORD r = CopyOut(full, buf, size);
	if (filePart && r < size)
	{
		CH *last = nullptr;
		for (CH *q = buf; *q; ++q) if (*q == '/') last = q;
		*filePart = (last && last[1]) ? last + 1 : nullptr;
	}
	return r;
}
} // namespace compat

using namespace compat;

extern "C" {

FILE *compat_fopen_utf8(const char *path, const char *mode)
{
	// MSVC mode extras: "t" (text), "S"/"R"/"T"/"D"/"N" hints and ", ccs=UTF-8|UTF-16LE|UNICODE" (encoded text)
	std::string m;
	const char *ccs = strstr(mode, "ccs=");
	for (const char *p = mode; *p && *p != ','; ++p)
		if (*p != 't' && *p != 'S' && *p != 'R' && *p != 'T' && *p != 'D' && *p != 'N' && *p != ' ') m.push_back(*p);
	FILE *f = fopen(MapPath(path).c_str(), m.c_str());
	if (f && ccs && m[0] == 'r')
	{
		// MSVC drops the byte-order mark of an encoded text file (the wide stdio here reads UTF-8)
		unsigned char bom[3];
		size_t n = fread(bom, 1, 3, f);
		if (!(n == 3 && bom[0] == 0xEF && bom[1] == 0xBB && bom[2] == 0xBF)) fseek(f, 0, SEEK_SET);
	}
	return f;
}

// ---------------------------------------------------------------- open / read / write
HANDLE WINAPI CreateFileA(LPCSTR name, DWORD access, DWORD, LPSECURITY_ATTRIBUTES, DWORD disposition, DWORD flags, HANDLE)
{
	if (!name) { SetLastError(ERROR_INVALID_PARAMETER); return INVALID_HANDLE_VALUE; }
	return Open(M(name), access, disposition, flags);
}
HANDLE WINAPI CreateFileW(LPCWSTR name, DWORD access, DWORD, LPSECURITY_ATTRIBUTES, DWORD disposition, DWORD flags, HANDLE)
{
	if (!name) { SetLastError(ERROR_INVALID_PARAMETER); return INVALID_HANDLE_VALUE; }
	return Open(M(name), access, disposition, flags);
}

BOOL WINAPI ReadFile(HANDLE h, LPVOID buf, DWORD n, LPDWORD readOut, LPOVERLAPPED ov)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	size_t done = 0;
	while (done < n)
	{
		ssize_t r = ov ? pread(f->fd, (char *)buf + done, n - done, (off_t)(OvOffset(ov) + done))
		               : read(f->fd, (char *)buf + done, n - done);
		if (r < 0)
		{
			if (errno == EINTR) continue;
			int e = errno;
			if (readOut) *readOut = (DWORD)done;
			if (ov) Complete(ov, (DWORD)ErrorFromErrno(e), (DWORD)done);
			SetErrno(e);
			return FALSE;
		}
		if (r == 0) break;
		done += (size_t)r;
		if (f->fd <= 2) break;	// console: return what's there
	}
	if (readOut) *readOut = (DWORD)done;
	if (ov) Complete(ov, 0, (DWORD)done);
	return TRUE;
}

BOOL WINAPI WriteFile(HANDLE h, LPCVOID buf, DWORD n, LPDWORD writtenOut, LPOVERLAPPED ov)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	size_t done = 0;
	bool append = ov && ov->Offset == 0xFFFFFFFF && ov->OffsetHigh == 0xFFFFFFFF;
	while (done < n)
	{
		ssize_t r = (ov && !append) ? pwrite(f->fd, (const char *)buf + done, n - done, (off_t)(OvOffset(ov) + done))
		                            : write(f->fd, (const char *)buf + done, n - done);
		if (r < 0)
		{
			if (errno == EINTR) continue;
			int e = errno;
			if (writtenOut) *writtenOut = (DWORD)done;
			if (ov) Complete(ov, (DWORD)ErrorFromErrno(e), (DWORD)done);
			SetErrno(e);
			return FALSE;
		}
		done += (size_t)r;
	}
	if (writtenOut) *writtenOut = (DWORD)done;
	if (ov) Complete(ov, 0, (DWORD)done);
	return TRUE;
}

BOOL WINAPI ReadFileEx(HANDLE h, LPVOID buf, DWORD n, LPOVERLAPPED ov, LPOVERLAPPED_COMPLETION_ROUTINE done)
{
	DWORD got = 0;
	BOOL ok = ReadFile(h, buf, n, &got, ov);
	if (done) done(ok ? 0 : GetLastError(), got, ov);	// completion runs at once instead of in an alertable wait
	return ok;
}

BOOL WINAPI GetOverlappedResult(HANDLE, LPOVERLAPPED ov, LPDWORD n, BOOL)
{
	if (n) *n = (DWORD)ov->InternalHigh;
	if (ov->Internal) { SetLastError((DWORD)ov->Internal); return FALSE; }
	return TRUE;
}
BOOL WINAPI CancelIo(HANDLE) { return TRUE; }
BOOL WINAPI CancelIoEx(HANDLE, LPOVERLAPPED) { SetLastError(ERROR_NOT_FOUND); return FALSE; }

BOOL WINAPI FlushFileBuffers(HANDLE h)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	if (f->fd > 2 && fsync(f->fd) != 0) { SetErrno(errno); return FALSE; }
	return TRUE;
}

BOOL WINAPI SetFilePointerEx(HANDLE h, LARGE_INTEGER dist, PLARGE_INTEGER newPos, DWORD method)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	int whence = method == FILE_BEGIN ? SEEK_SET : method == FILE_CURRENT ? SEEK_CUR : SEEK_END;
	off_t r = lseek(f->fd, (off_t)dist.QuadPart, whence);
	if (r < 0) { SetErrno(errno == EINVAL ? EINVAL : errno); SetLastError(ERROR_NEGATIVE_SEEK); return FALSE; }
	if (newPos) newPos->QuadPart = r;
	return TRUE;
}
DWORD WINAPI SetFilePointer(HANDLE h, LONG lo, PLONG hi, DWORD method)
{
	LARGE_INTEGER d, p;
	d.QuadPart = hi ? (((LONGLONG)*hi) << 32) | (DWORD)lo : (LONGLONG)lo;
	if (!SetFilePointerEx(h, d, &p, method)) return INVALID_SET_FILE_POINTER;
	if (hi) *hi = (LONG)(p.QuadPart >> 32);
	SetLastError(ERROR_SUCCESS);
	return (DWORD)p.QuadPart;
}
BOOL WINAPI SetEndOfFile(HANDLE h)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	off_t pos = lseek(f->fd, 0, SEEK_CUR);
	if (pos < 0 || ftruncate(f->fd, pos) != 0) { SetErrno(errno); return FALSE; }
	return TRUE;
}

BOOL WINAPI GetFileSizeEx(HANDLE h, PLARGE_INTEGER size)
{
	KFile *f = FileFromHandle(h);
	struct stat st;
	if (!f || fstat(f->fd, &st) != 0) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	size->QuadPart = st.st_size;
	return TRUE;
}
DWORD WINAPI GetFileSize(HANDLE h, LPDWORD hi)
{
	LARGE_INTEGER s;
	if (!GetFileSizeEx(h, &s)) return INVALID_FILE_SIZE;
	if (hi) *hi = (DWORD)(s.QuadPart >> 32);
	return (DWORD)s.QuadPart;
}
DWORD WINAPI GetFileType(HANDLE h)
{
	KFile *f = FileFromHandle(h);
	struct stat st;
	if (!f || fstat(f->fd, &st) != 0) return FILE_TYPE_UNKNOWN;
	if (S_ISCHR(st.st_mode)) return FILE_TYPE_CHAR;
	if (S_ISFIFO(st.st_mode) || S_ISSOCK(st.st_mode)) return FILE_TYPE_PIPE;
	return FILE_TYPE_DISK;
}

BOOL WINAPI GetFileTime(HANDLE h, LPFILETIME c, LPFILETIME a, LPFILETIME w)
{
	KFile *f = FileFromHandle(h);
	struct stat st;
	if (!f || fstat(f->fd, &st) != 0) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	if (c) *c = ToFileTime(st.st_birthtimespec);
	if (a) *a = ToFileTime(st.st_atimespec);
	if (w) *w = ToFileTime(st.st_mtimespec);
	return TRUE;
}
BOOL WINAPI SetFileTime(HANDLE h, const FILETIME *, const FILETIME *a, const FILETIME *w)
{
	KFile *f = FileFromHandle(h);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	struct timespec ts[2];
	ts[0].tv_nsec = UTIME_OMIT; ts[1].tv_nsec = UTIME_OMIT;
	if (a) ts[0] = FromFileTime(*a);
	if (w) ts[1] = FromFileTime(*w);
	if (futimens(f->fd, ts) != 0) { SetErrno(errno); return FALSE; }
	return TRUE;
}

BOOL WINAPI GetFileInformationByHandle(HANDLE h, LPBY_HANDLE_FILE_INFORMATION info)
{
	KFile *f = FileFromHandle(h);
	struct stat st;
	if (!f || fstat(f->fd, &st) != 0) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	memset(info, 0, sizeof(*info));
	info->dwFileAttributes = AttributesFromStat(st, f->path.c_str());
	info->ftCreationTime = ToFileTime(st.st_birthtimespec);
	info->ftLastAccessTime = ToFileTime(st.st_atimespec);
	info->ftLastWriteTime = ToFileTime(st.st_mtimespec);
	info->dwVolumeSerialNumber = (DWORD)st.st_dev;
	info->nFileSizeHigh = (DWORD)((uint64_t)st.st_size >> 32);
	info->nFileSizeLow = (DWORD)st.st_size;
	info->nNumberOfLinks = (DWORD)st.st_nlink;
	info->nFileIndexHigh = (DWORD)((uint64_t)st.st_ino >> 32);
	info->nFileIndexLow = (DWORD)st.st_ino;
	return TRUE;
}

// ---------------------------------------------------------------- paths: delete / copy / move / dirs / attributes
BOOL WINAPI DeleteFileA(LPCSTR n) { std::string p = M(n); if (unlink(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }
BOOL WINAPI DeleteFileW(LPCWSTR n) { std::string p = M(n); if (unlink(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }
BOOL WINAPI CopyFileA(LPCSTR a, LPCSTR b, BOOL fail) { return Copy(M(a), M(b), fail); }
BOOL WINAPI CopyFileW(LPCWSTR a, LPCWSTR b, BOOL fail) { return Copy(M(a), M(b), fail); }
BOOL WINAPI MoveFileA(LPCSTR a, LPCSTR b) { return Move(M(a), M(b), MOVEFILE_COPY_ALLOWED); }
BOOL WINAPI MoveFileW(LPCWSTR a, LPCWSTR b) { return Move(M(a), M(b), MOVEFILE_COPY_ALLOWED); }
BOOL WINAPI MoveFileExA(LPCSTR a, LPCSTR b, DWORD fl) { if (!b) return DeleteFileA(a); return Move(M(a), M(b), fl); }
BOOL WINAPI MoveFileExW(LPCWSTR a, LPCWSTR b, DWORD fl) { if (!b) return DeleteFileW(a); return Move(M(a), M(b), fl); }
BOOL WINAPI ReplaceFileA(LPCSTR replaced, LPCSTR replacement, LPCSTR backup, DWORD, LPVOID, LPVOID)
{
	if (backup && !Copy(M(replaced), M(backup), FALSE)) return FALSE;
	return Move(M(replacement), M(replaced), MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED);
}
BOOL WINAPI CreateDirectoryA(LPCSTR n, LPSECURITY_ATTRIBUTES) { return MakeDir(M(n)); }
BOOL WINAPI CreateDirectoryW(LPCWSTR n, LPSECURITY_ATTRIBUTES) { return MakeDir(M(n)); }
BOOL WINAPI RemoveDirectoryA(LPCSTR n) { std::string p = M(n); if (rmdir(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }
BOOL WINAPI RemoveDirectoryW(LPCWSTR n) { std::string p = M(n); if (rmdir(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }
DWORD WINAPI GetFileAttributesA(LPCSTR n) { return Attributes(M(n)); }
DWORD WINAPI GetFileAttributesW(LPCWSTR n) { return Attributes(M(n)); }
BOOL WINAPI GetFileAttributesExA(LPCSTR n, GET_FILEEX_INFO_LEVELS, LPVOID info) { return AttributesEx(M(n), info); }
BOOL WINAPI GetFileAttributesExW(LPCWSTR n, GET_FILEEX_INFO_LEVELS, LPVOID info) { return AttributesEx(M(n), info); }
static BOOL SetAttrs(const std::string &p, DWORD attrs)
{
	struct stat st;
	if (stat(p.c_str(), &st) != 0) { SetOpenError(errno, p); return FALSE; }
	mode_t m = st.st_mode & 07777;
	m = (attrs & FILE_ATTRIBUTE_READONLY) ? (m & ~(mode_t)0222) : (m | S_IWUSR);
	chmod(p.c_str(), m);
	return TRUE;
}
BOOL WINAPI SetFileAttributesA(LPCSTR n, DWORD a) { return SetAttrs(M(n), a); }
BOOL WINAPI SetFileAttributesW(LPCWSTR n, DWORD a) { return SetAttrs(M(n), a); }

// ---------------------------------------------------------------- find
HANDLE WINAPI FindFirstFileA(LPCSTR n, LPWIN32_FIND_DATAA d) { return FindFirst(M(n), d); }
HANDLE WINAPI FindFirstFileW(LPCWSTR n, LPWIN32_FIND_DATAW d) { return FindFirst(M(n), d); }
HANDLE WINAPI FindFirstFileExA(LPCSTR n, FINDEX_INFO_LEVELS, LPVOID d, FINDEX_SEARCH_OPS, LPVOID, DWORD) { return FindFirst(M(n), (WIN32_FIND_DATAA *)d); }
HANDLE WINAPI FindFirstFileExW(LPCWSTR n, FINDEX_INFO_LEVELS, LPVOID d, FINDEX_SEARCH_OPS, LPVOID, DWORD) { return FindFirst(M(n), (WIN32_FIND_DATAW *)d); }
BOOL WINAPI FindNextFileA(HANDLE h, LPWIN32_FIND_DATAA d) { return FindNext(h, d); }
BOOL WINAPI FindNextFileW(HANDLE h, LPWIN32_FIND_DATAW d) { return FindNext(h, d); }
BOOL WINAPI FindClose(HANDLE h)
{
	KFind *f = Get<KFind>(h, KType::Find);
	if (!f) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	Release(f);
	return TRUE;
}
HANDLE WINAPI FindFirstChangeNotificationA(LPCSTR, BOOL, DWORD) { SetLastError(ERROR_NOT_SUPPORTED); return INVALID_HANDLE_VALUE; }
BOOL WINAPI FindNextChangeNotification(HANDLE) { return FALSE; }
BOOL WINAPI FindCloseChangeNotification(HANDLE) { return TRUE; }

// ---------------------------------------------------------------- directories and names
DWORD WINAPI GetCurrentDirectoryA(DWORD size, LPSTR buf)
{
	char cwd[PATH_MAX];
	if (!getcwd(cwd, sizeof(cwd))) { SetErrno(errno); return 0; }
	return CopyOut(std::string(cwd), buf, size);
}
DWORD WINAPI GetCurrentDirectoryW(DWORD size, LPWSTR buf)
{
	char cwd[PATH_MAX];
	if (!getcwd(cwd, sizeof(cwd))) { SetErrno(errno); return 0; }
	return CopyOut(std::string(cwd), buf, size);
}
BOOL WINAPI SetCurrentDirectoryA(LPCSTR n) { std::string p = M(n); if (chdir(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }
BOOL WINAPI SetCurrentDirectoryW(LPCWSTR n) { std::string p = M(n); if (chdir(p.c_str()) == 0) return TRUE; SetOpenError(errno, p); return FALSE; }

DWORD WINAPI GetFullPathNameA(LPCSTR n, DWORD size, LPSTR buf, LPSTR *filePart) { return FullPathName(M(n), size, buf, filePart); }
DWORD WINAPI GetFullPathNameW(LPCWSTR n, DWORD size, LPWSTR buf, LPWSTR *filePart) { return FullPathName(M(n), size, buf, filePart); }

static std::string TempDir()
{
	char buf[PATH_MAX];
#ifdef __ANDROID__
	size_t n = (size_t)snprintf(buf, sizeof(buf), "%s", getenv("TMPDIR") ? getenv("TMPDIR") : "/data/local/tmp");
#else
	size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, buf, sizeof(buf));
#endif
	std::string d = (n > 0 && n <= sizeof(buf)) ? buf : "/tmp/";
	if (d.back() != '/') d += "/";
	return d;
}
DWORD WINAPI GetTempPathA(DWORD size, LPSTR buf) { return CopyOut(TempDir(), buf, size); }
DWORD WINAPI GetTempPathW(DWORD size, LPWSTR buf) { return CopyOut(TempDir(), buf, size); }
UINT WINAPI GetTempFileNameA(LPCSTR dir, LPCSTR prefix, UINT unique, LPSTR out)
{
	std::string d = M(dir);
	if (!d.empty() && d.back() != '/') d += "/";
	std::string pre = prefix ? std::string(prefix).substr(0, 3) : "tmp";
	for (UINT u = unique ? unique : (UINT)(getpid() ^ (UINT)time(NULL)) & 0xFFFF; ; u = (u + 1) & 0xFFFF)
	{
		if (!u) continue;
		char name[32];
		snprintf(name, sizeof(name), "%s%X.tmp", pre.c_str(), u);
		std::string full = d + name;
		if (unique) { strlcpy(out, full.c_str(), MAX_PATH); return unique; }
		int fd = open(full.c_str(), O_CREAT | O_EXCL | O_WRONLY, 0644);
		if (fd >= 0) { close(fd); strlcpy(out, full.c_str(), MAX_PATH); return u; }
		if (errno != EEXIST) { SetOpenError(errno, full); return 0; }
	}
}
UINT WINAPI GetWindowsDirectoryA(LPSTR buf, UINT size) { return CopyOut(std::string("/System"), buf, size); }
UINT WINAPI GetSystemDirectoryA(LPSTR buf, UINT size) { return CopyOut(std::string("/System/Library"), buf, size); }
UINT WINAPI GetSystemDirectoryW(LPWSTR buf, UINT size) { return CopyOut(std::string("/System/Library"), buf, size); }

static BOOL FreeSpace(const std::string &p, PULARGE_INTEGER availToCaller, PULARGE_INTEGER total, PULARGE_INTEGER freeBytes)
{
	struct statfs s;
	if (statfs(p.empty() ? "." : p.c_str(), &s) != 0) { SetOpenError(errno, p); return FALSE; }
	if (availToCaller) availToCaller->QuadPart = (ULONGLONG)s.f_bavail * s.f_bsize;
	if (total) total->QuadPart = (ULONGLONG)s.f_blocks * s.f_bsize;
	if (freeBytes) freeBytes->QuadPart = (ULONGLONG)s.f_bfree * s.f_bsize;
	return TRUE;
}
BOOL WINAPI GetDiskFreeSpaceExA(LPCSTR n, PULARGE_INTEGER a, PULARGE_INTEGER t, PULARGE_INTEGER f) { return FreeSpace(n ? M(n) : std::string("."), a, t, f); }
BOOL WINAPI GetDiskFreeSpaceExW(LPCWSTR n, PULARGE_INTEGER a, PULARGE_INTEGER t, PULARGE_INTEGER f) { return FreeSpace(n ? M(n) : std::string("."), a, t, f); }
UINT WINAPI GetDriveTypeA(LPCSTR) { return DRIVE_FIXED; }
UINT WINAPI GetDriveTypeW(LPCWSTR) { return DRIVE_FIXED; }
DWORD WINAPI GetLogicalDrives(void) { return 1u << 2; }	// C:
BOOL WINAPI GetVolumeInformationA(LPCSTR, LPSTR name, DWORD nameSize, LPDWORD serial, LPDWORD maxComp, LPDWORD flags, LPSTR fs, DWORD fsSize)
{
	struct statfs s;
	statfs(DataDir().c_str(), &s);
	if (name && nameSize) strlcpy(name, "Macintosh HD", nameSize);
#ifdef __ANDROID__
	if (serial) *serial = (DWORD)(s.f_fsid.__val[0] ^ s.f_fsid.__val[1]);
#else
	if (serial) *serial = (DWORD)(s.f_fsid.val[0] ^ s.f_fsid.val[1]);
#endif
	if (maxComp) *maxComp = 255;
	if (flags) *flags = 0;
	if (fs && fsSize) strlcpy(fs, "NTFS", fsSize);
	return TRUE;
}
BOOL WINAPI AreFileApisANSI(void) { return TRUE; }

// ---------------------------------------------------------------- console / std handles
HANDLE WINAPI GetStdHandle(DWORD which)
{
	if (which == STD_INPUT_HANDLE || which == STD_OUTPUT_HANDLE || which == STD_ERROR_HANDLE) return (HANDLE)(LONG_PTR)(int)which;
	SetLastError(ERROR_INVALID_PARAMETER);
	return INVALID_HANDLE_VALUE;
}
BOOL WINAPI SetStdHandle(DWORD, HANDLE) { return TRUE; }

} // extern "C"
