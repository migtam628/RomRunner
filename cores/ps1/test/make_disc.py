#!/usr/bin/env python3
"""Makes a bootable PS1 disc image (.bin/.cue) from a PS-EXE, to test the
whole start-up path: BIOS, CD drive, file system, program.

  make_disc.py program.exe out.cue
"""
import struct
import sys

SECTOR = 2048


def both16(v):
    return struct.pack('<H', v) + struct.pack('>H', v)


def both32(v):
    return struct.pack('<I', v) + struct.pack('>I', v)


def record(name, lba, size, directory=False):
    date = bytes([126, 1, 1, 0, 0, 0, 0])
    body = bytes([0]) + both32(lba) + both32(size) + date + bytes([2 if directory else 0, 0, 0]) + both16(1) + bytes([len(name)]) + name
    if len(name) % 2 == 0:
        body += b'\0'
    body += bytes(14)   # CD-XA attributes
    return bytes([len(body) + 1]) + body


def pad(data):
    return data + bytes(-len(data) % SECTOR)


def main():
    exe = open(sys.argv[1], 'rb').read()
    out = sys.argv[2]
    cnf = b'BOOT = cdrom:\\PSX.EXE;1\r\nTCB = 4\r\nEVENT = 10\r\nSTACK = 801FFFF0\r\n'
    root, files = 22, 23
    exe_at = files + 1
    root_dir = pad(record(b'\0', root, SECTOR, True) + record(b'\1', root, SECTOR, True)
                   + record(b'PSX.EXE;1', exe_at, len(pad(exe))) + record(b'SYSTEM.CNF;1', files, len(cnf)))
    total = exe_at + len(pad(exe)) // SECTOR
    path_l = bytes([1, 0]) + struct.pack('<IH', root, 1) + b'\0\0'
    path_m = bytes([1, 0]) + struct.pack('>IH', root, 1) + b'\0\0'
    pvd = b'\x01CD001\x01\0' + b'PLAYSTATION'.ljust(32) + b'ROMRUNNER_TEST'.ljust(32) + bytes(8) + both32(total) + bytes(32)
    pvd += both16(1) + both16(1) + both16(SECTOR) + both32(len(path_l)) + struct.pack('<II', 18, 19) + struct.pack('>II', 20, 21)
    pvd += record(b'\0', root, SECTOR, True)[:34].ljust(34, b'\0')
    pvd = pvd.ljust(1024, b' ')
    sectors = [bytes(SECTOR)] * 16 + [pad(pvd), pad(b'\xffCD001\x01'), pad(path_l), pad(path_l), pad(path_m), pad(path_m), root_dir, pad(cnf)]
    data = pad(exe)
    sectors += [data[i:i + SECTOR] for i in range(0, len(data), SECTOR)]
    sectors += [bytes(SECTOR)] * 150
    bcd = lambda v: v // 10 << 4 | v % 10
    with open(out[:-4] + '.bin', 'wb') as f:
        for n, s in enumerate(sectors):
            a = n + 150
            head = b'\0' + b'\xff' * 10 + b'\0' + bytes([bcd(a // 4500), bcd(a // 75 % 60), bcd(a % 75), 2])
            f.write(head + bytes([0, 0, 8, 0]) * 2 + s + bytes(280))
    name = out[:-4].replace('\\', '/').split('/')[-1]
    with open(out, 'w') as f:
        f.write(f'FILE "{name}.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n')


if __name__ == '__main__':
    main()
