// Applies the archive decryption patches made by tools/rpfdecrypt/rpf_decrypt.py (mkpatch) to the game data, for the
// iPhone build: its data arrives as the Windows install has it (moved over from Madeira in the Files app) and the
// patches next to it. Same checks as rpf_decrypt.py applypatch: the archive size must match, ranges that already
// hold the new bytes are skipped, and a range is only written if its current bytes have the recorded CRC32.
//
// Patch file (<archive path>.rpfpatch): zlib( "RPFP" u32 version, u64 archive size, u32 count,
//                                              count x (u64 offset, u32 length, u32 crc32 of the old bytes, new bytes) )
#include "paths.h"

#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

namespace fs = std::filesystem;

namespace compat {

static bool ReadFile(const std::string &path, std::vector<unsigned char> &out)
{
	int fd = open(path.c_str(), O_RDONLY);
	if (fd < 0) return false;
	struct stat st;
	bool ok = fstat(fd, &st) == 0;
	if (ok)
	{
		out.resize((size_t)st.st_size);
		size_t got = 0;
		while (ok && got < out.size())
		{
			ssize_t n = read(fd, out.data() + got, out.size() - got);
			if (n <= 0) ok = false;
			else got += (size_t)n;
		}
	}
	close(fd);
	return ok;
}

static bool Inflate(const std::vector<unsigned char> &in, std::vector<unsigned char> &out)
{
	z_stream z;
	memset(&z, 0, sizeof(z));
	if (inflateInit(&z) != Z_OK) return false;
	z.next_in = (Bytef *)in.data();
	z.avail_in = (uInt)in.size();
	out.resize(in.size() * 3 + 4096);
	int r;
	do
	{
		if (z.total_out == out.size()) out.resize(out.size() * 2);
		z.next_out = out.data() + z.total_out;
		z.avail_out = (uInt)(out.size() - z.total_out);
		r = inflate(&z, Z_NO_FLUSH);
	} while (r == Z_OK);
	out.resize(z.total_out);
	inflateEnd(&z);
	return r == Z_STREAM_END;
}

template <class T> static T Get(const unsigned char *p) { T v; memcpy(&v, p, sizeof(v)); return v; }

// One archive: false (and a line on stderr) if the patch doesn't fit this data.
static bool ApplyOne(const std::string &patchPath, const std::string &target)
{
	std::vector<unsigned char> raw, data;
	if (!ReadFile(patchPath, raw) || !Inflate(raw, data) || data.size() < 20 || memcmp(data.data(), "RPFP", 4) != 0)
	{
		fprintf(stderr, "datapatch: %s: not a patch\n", patchPath.c_str());
		return false;
	}
	const uint64_t size = Get<uint64_t>(&data[8]);
	const uint32_t count = Get<uint32_t>(&data[16]);
	int fd = open(target.c_str(), O_RDWR);
	struct stat st;
	if (fd < 0 || fstat(fd, &st) != 0 || (uint64_t)st.st_size != size)
	{
		fprintf(stderr, "datapatch: %s: missing or a different size than the patch expects\n", target.c_str());
		if (fd >= 0) close(fd);
		return false;
	}
	size_t pos = 20;
	std::vector<unsigned char> cur;
	bool ok = true;
	for (uint32_t i = 0; i < count && ok; i++)
	{
		if (pos + 16 > data.size()) { ok = false; break; }
		const uint64_t off = Get<uint64_t>(&data[pos]);
		const uint32_t n = Get<uint32_t>(&data[pos + 8]);
		const uint32_t crc = Get<uint32_t>(&data[pos + 12]);
		pos += 16;
		if (pos + n > data.size()) { ok = false; break; }
		const unsigned char *repl = &data[pos];
		pos += n;
		cur.resize(n);
		if (pread(fd, cur.data(), n, (off_t)off) != (ssize_t)n) { ok = false; break; }
		if (memcmp(cur.data(), repl, n) == 0) continue;		// already converted
		if ((uint32_t)crc32(0, cur.data(), n) != crc)
		{
			fprintf(stderr, "datapatch: %s: bytes at %#llx don't match the patch source\n", target.c_str(), (unsigned long long)off);
			ok = false;
			break;
		}
		if (pwrite(fd, repl, n, (off_t)off) != (ssize_t)n) ok = false;
	}
	close(fd);
	return ok;
}

// Applies every <rel>.rpfpatch under patchDir to dataDir/<rel>. On success writes dataDir/.macport_decrypted and
// removes patchDir. progress(done, total, name) is called before each archive.
bool ApplyDataPatches(const std::string &patchDir, const std::string &dataDir, void (*progress)(int, int, const char *))
{
	std::error_code ec;
	std::vector<std::string> patches;
	for (fs::recursive_directory_iterator it(patchDir, ec), end; !ec && it != end; it.increment(ec))
		if (it->is_regular_file(ec) && it->path().extension() == ".rpfpatch") patches.push_back(it->path().string());
	if (ec || patches.empty()) return false;
	int done = 0, failed = 0;
	for (const std::string &p : patches)
	{
		std::string rel = fs::path(p).lexically_relative(patchDir).string();
		rel.resize(rel.size() - strlen(".rpfpatch"));
		if (progress) progress(done, (int)patches.size(), rel.c_str());
		if (!ApplyOne(p, dataDir + "/" + rel)) failed++;
		done++;
	}
	fprintf(stderr, "datapatch: %d archives, %d failed\n", done, failed);
	if (failed) return false;
	if (FILE *f = fopen((dataDir + "/.macport_decrypted").c_str(), "w")) fclose(f);
	fs::remove_all(patchDir, ec);
	return true;
}

// The October 18 fix (2026-10-31, the user: "add a october 18 patch check. if they dont have it write a message, like all
// the other warning messages"). The data conversion left five update2.rpf scripts encrypted (re_rescuehostage, trevor3,
// towing, am_mp_casino, gb_biker_driveby_assassin: the Paleto Bay freeze, the Friends Reunited crash); the 18 Oct patch
// decrypts them. Found by name, so any conversion of the data is checked, not only the 16 Oct phone set's offsets: a
// script counts as fixed when its body is a zstd frame (tools/zstd_convert.py) or a raw deflate stream of exactly the
// size its flags give (rpf_decrypt.py's inflates_to; the encrypted bytes start like a tiny complete deflate stream).

// datResourceInfo::Sizes::GetSize with the PC leaf size (rpf_decrypt.py rsc_size): one segment's bytes
static uint64_t ResourceSize(uint32_t flags)
{
	const uint64_t leaf = 8192ull << (flags & 0xF);
	uint64_t size = ((((flags >> 4) & 1) << 4) + (((flags >> 5) & 3) << 3) + (((flags >> 7) & 0xF) << 2) +
	                 (((flags >> 11) & 0x3F) << 1) + ((flags >> 17) & 0x7F)) * leaf;
	for (int bit = 24, div = 2; bit <= 27; bit++, div *= 2)
		if ((flags >> bit) & 1) size += leaf / div;
	return size;
}

static bool InflatesTo(const std::vector<unsigned char> &in, uint64_t size)
{
	if (in.size() >= 4 && in[0] == 0x28 && in[1] == 0xB5 && in[2] == 0x2F && in[3] == 0xFD) return true;	// zstd
	if (size == 0 || size > (64u << 20)) return false;
	z_stream z;
	memset(&z, 0, sizeof(z));
	if (inflateInit2(&z, -15) != Z_OK) return false;
	std::vector<unsigned char> out((size_t)size + 1);
	z.next_in = (Bytef *)in.data();
	z.avail_in = (uInt)in.size();
	z.next_out = out.data();
	z.avail_out = (uInt)out.size();
	int r;
	do r = inflate(&z, Z_NO_FLUSH); while (r == Z_OK && z.avail_out && z.avail_in);
	const bool ok = r == Z_STREAM_END && z.total_out == size;
	inflateEnd(&z);
	return ok;
}

// One archive's table at base (RPF7, its names in the clear): the five scripts' entries checked, nested archives looked
// into (two levels); *found counts the five met
static void CheckArchive(int fd, uint64_t base, uint64_t size, int depth, int *found, std::vector<std::string> *broken)
{
	static const char *const kScripts[] = { "re_rescuehostage.ysc", "trevor3.ysc", "towing.ysc", "am_mp_casino.ysc", "gb_biker_driveby_assassin.ysc" };
	unsigned char head[16];
	if (pread(fd, head, 16, (off_t)base) != 16 || Get<uint32_t>(head) != 0x52504637 || Get<uint32_t>(head + 12) != 0)
		return;	// not RPF7, or its table encrypted (data never converted: the game can't read it either)
	const uint32_t count = Get<uint32_t>(head + 4), heapField = Get<uint32_t>(head + 8);
	const uint32_t shift = (heapField >> 28) & 7, heapSize = heapField & 0xFFFFFFF;
	const uint64_t entriesSize = ((uint64_t)count * 16 + 15) & ~15ull;
	if ((heapField & 0x80000000) || count > 200000 || 16 + entriesSize + heapSize > size) return;
	std::vector<unsigned char> toc(entriesSize + heapSize);
	if (pread(fd, toc.data(), toc.size(), (off_t)(base + 16)) != (ssize_t)toc.size()) return;
	for (uint32_t i = 0; i < count; i++)
	{
		const uint64_t lo = Get<uint64_t>(&toc[i * 16]);
		const uint32_t a = Get<uint32_t>(&toc[i * 16 + 8]), b = Get<uint32_t>(&toc[i * 16 + 12]);
		const uint64_t nameAt = (lo & 0xFFFF) << shift, consumed = (lo >> 16) & 0xFFFFFF, fileOff = (lo >> 40) & 0x7FFFFF;
		if (fileOff == 0x7FFFFF || nameAt >= heapSize) continue;	// a directory
		const char *name = (const char *)&toc[entriesSize + nameAt];
		const size_t nameLen = strnlen(name, heapSize - nameAt);
		const uint64_t at = base + (fileOff << 9);
		if (!(lo >> 63))	// a file: a nested archive is looked into
		{
			if (depth < 2 && consumed == 0 && nameLen > 4 && !strcasecmp(name + nameLen - 4, ".rpf") && (fileOff << 9) + a <= size)
				CheckArchive(fd, at, a, depth + 1, found, broken);
			continue;
		}
		for (const char *script : kScripts)
		{
			if (strcasecmp(name, script) || consumed <= 16 || consumed == 0xFFFFFF || (fileOff << 9) + consumed > size) continue;
			(*found)++;
			std::vector<unsigned char> body((size_t)consumed - 16);
			if (pread(fd, body.data(), body.size(), (off_t)(at + 16)) != (ssize_t)body.size() || !InflatesTo(body, ResourceSize(a) + ResourceSize(b)))
				broken->push_back(std::string(name, nameLen));
		}
	}
}

int CheckOct18Fix(const std::string &dataDir, std::vector<std::string> *broken)
{
	std::vector<std::string> bad;
	const int fd = open((dataDir + "/update/update2.rpf").c_str(), O_RDONLY);
	struct stat st;
	if (fd < 0 || fstat(fd, &st) != 0)
	{
		if (fd >= 0) close(fd);
		return -1;
	}
	int found = 0;
	CheckArchive(fd, 0, (uint64_t)st.st_size, 0, &found, &bad);
	close(fd);
	if (broken) *broken = bad;
	return !found ? -1 : bad.empty() ? 1 : 0;
}

} // namespace compat
