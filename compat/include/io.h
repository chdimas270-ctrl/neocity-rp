// MSVC <io.h>
#pragma once
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <stdio.h>
#define _access     access
#define _open       open
#define _close      close
#define _read       read
#define _write      write
#define _lseek      lseek
#define _lseeki64   lseek
#define _telli64(fd) lseek((fd), 0, SEEK_CUR)
#define _unlink     unlink
#define _dup        dup
#define _dup2       dup2
#define _isatty     isatty
#define _chmod      chmod
#define _umask      umask
#define _O_RDONLY   O_RDONLY
#define _O_WRONLY   O_WRONLY
#define _O_RDWR     O_RDWR
#define _O_CREAT    O_CREAT
#define _O_TRUNC    O_TRUNC
#define _O_APPEND   O_APPEND
#define _O_EXCL     O_EXCL
#define _O_BINARY   0
#define _O_TEXT     0
#define O_BINARY    0
#define O_TEXT      0
#define _S_IREAD    S_IRUSR
#define _S_IWRITE   S_IWUSR
static inline long long _filelengthi64(int fd) { struct stat st; return fstat(fd, &st) == 0 ? (long long)st.st_size : -1; }
static inline long _filelength(int fd) { return (long)_filelengthi64(fd); }
static inline int _chsize(int fd, long size) { return ftruncate(fd, size); }
