#!/usr/bin/env python3
# platform: host-agnostic -- inspect and replay one prefix of an E1 disk-image write trace
"""crash-log.py summary LOG | check-ack-flush LOG | apply LOG FRESH_IMAGE NEW_COPY PREFIX

Records are LFS1, a kind byte (W, F, D, A), three zero bytes, signed 64-bit
offset, unsigned 64-bit length, and the written bytes. An A marker's offset
carries a consecutive ordinal starting at 1; its payload is f#OPEN_ID:/path
or d#OPEN_ID:/path for the completed file or directory fsync callback.
The path is where the handle opened; it can be stale after a rename.
PREFIX counts whole records, from 0. Legacy W/F/D traces remain valid.
The driver makes NEW_COPY exclusively from FRESH_IMAGE for each prefix. It will
never open an existing copy for writing.
"""
import json
import os
import struct
import sys

HEADER = 24
CHUNK = 1024 * 1024


def ack_identity(data):
    try:
        label, path = data.split(b':', 1)
        kind, token = label[:1], label[2:]
        if label[1:2] != b'#' or kind not in (b'f', b'd') or not 1 <= len(token) <= 20 or \
                token[:1] == b'0' or any(c < 48 or c > 57 for c in token) or \
                not path.startswith(b'/') or len(path) >= 4096 or b'\0' in path:
            raise ValueError
        number = int(token)
        if number > 2**64 - 1:
            raise ValueError
        return kind, number, path
    except ValueError:
        raise ValueError('invalid acknowledgment identity: %r' % data)


def records(path):
    result = []
    with open(path, 'rb') as log:
        end = os.fstat(log.fileno()).st_size
        ack_ordinal = 0
        while log.tell() < end:
            h = log.read(HEADER)
            if len(h) != HEADER or h[:4] != b'LFS1' or h[5:8] != b'\0\0\0':
                raise ValueError('bad or incomplete log header at %d' % (log.tell() - len(h)))
            kind = h[4:5]
            off, size = struct.unpack('<qQ', h[8:])
            if kind not in (b'W', b'F', b'D', b'A') or (kind == b'W' and (off < 0 or not size)) or \
                    (kind in (b'F', b'D') and (off or size)) or \
                    (kind == b'A' and (off != ack_ordinal + 1 or not 5 <= size <= 4118)):
                raise ValueError('invalid log record at %d' % (log.tell() - HEADER))
            if kind == b'A':
                ack_ordinal = off
            data = log.tell()
            if size > end - data:
                raise ValueError('incomplete write data at %d' % data)
            if kind == b'A':
                identity = log.read(size)
                try:
                    ack_identity(identity)
                except ValueError as error:
                    raise ValueError('invalid acknowledgment identity at %d: %s' % (data, error))
            result.append((kind, off, size, data))
            log.seek(data + size)
    return result


def require_sequential_ack_flushes(entries):
    """In the sequential E1 workload, each A must cover all earlier writes.

    A flush before an earlier acknowledgment cannot excuse later writes. A
    later flush cannot retroactively make an acknowledged write durable.
    """
    pending = False
    for prefix, (kind, ordinal, _, _) in enumerate(entries, 1):
        if kind == b'W':
            pending = True
        elif kind in (b'F', b'D'):
            pending = False
        elif kind == b'A' and pending:
            raise ValueError('acknowledgment %d at prefix %d has unflushed writes' %
                             (ordinal, prefix))


def apply(logpath, base, output, prefix, entries):
    if not 0 <= prefix <= len(entries):
        raise ValueError('prefix %d is outside 0..%d' % (prefix, len(entries)))
    with open(logpath, 'rb') as log:
        source = os.open(base, os.O_RDONLY)
        try:
            a, b = os.fstat(log.fileno()), os.fstat(source)
            if (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino):
                raise ValueError('the log and fresh image are the same file')
            for kind, off, size, _ in entries[:prefix]:
                if kind == b'W' and size > b.st_size - off:
                    raise ValueError('write lies beyond the fresh image: %d + %d > %d' % (off, size, b.st_size))
            fd = os.open(output, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
            try:
                while True:
                    chunk = os.read(source, CHUNK)
                    if not chunk:
                        break
                    at = 0
                    while at < len(chunk):
                        n = os.write(fd, chunk[at:])
                        if n <= 0:
                            raise OSError('fresh image copy made no progress')
                        at += n
                if os.fstat(fd).st_size != b.st_size:
                    raise ValueError('fresh image changed during its copy')
                for kind, off, size, data in entries[:prefix]:
                    if kind != b'W':
                        continue
                    log.seek(data)
                    while size:
                        chunk = log.read(min(size, CHUNK))
                        if not chunk:
                            raise ValueError('write data ended early')
                        at = 0
                        while at < len(chunk):
                            n = os.pwrite(fd, chunk[at:], off + at)
                            if n <= 0:
                                raise OSError('replay image write made no progress')
                            at += n
                        off += len(chunk)
                        size -= len(chunk)
                os.fsync(fd)
            except BaseException:
                os.unlink(output)
                raise
            finally:
                os.close(fd)
        finally:
            os.close(source)


def main(argv):
    if len(argv) == 3 and argv[1] == 'summary':
        entries = records(argv[2])
        print(json.dumps(dict(records=len(entries), writes=sum(k == b'W' for k, _, _, _ in entries),
                              flushes=sum(k in (b'F', b'D') for k, _, _, _ in entries),
                              acks=sum(k == b'A' for k, _, _, _ in entries),
                              bytes=(entries[-1][3] + entries[-1][2] if entries else 0))))
        return 0
    if len(argv) == 3 and argv[1] == 'check-ack-flush':
        require_sequential_ack_flushes(records(argv[2]))
        return 0
    if len(argv) == 6 and argv[1] == 'apply':
        entries = records(argv[2])
        apply(argv[2], argv[3], argv[4], int(argv[5]), entries)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv))
    except (OSError, ValueError) as e:
        print('crash-log.py: %s' % e, file=sys.stderr)
        sys.exit(1)
