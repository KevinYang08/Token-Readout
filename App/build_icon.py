"""Build a macOS icon from the checked-in PNG for all app variants."""
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

SIZES = {
    'icp4':16, 'icp5':32, 'ic11':32, 'ic12':64, 'ic07':128,
    'ic08':256, 'ic13':256, 'ic09':512, 'ic14':512, 'ic10':1024,
}


def chunk(kind, data):
    return struct.pack('>4sI', kind.encode('ascii'), len(data) + 8) + data


def build_icon(destination):
    source = Path(__file__).resolve().with_name('TokenAppIcon.png')
    if source.is_symlink() or not source.is_file():
        raise ValueError('缺少图标源文件或源文件是符号链接')
    with tempfile.TemporaryDirectory(prefix='ReadoutIcon-') as work:
        png = {}
        for size in sorted(set(SIZES.values())):
            out = Path(work) / f'{size}.png'
            subprocess.run(['/usr/bin/sips', '-z', str(size), str(size), source, '--out', out],
                           check=True, stdout=subprocess.DEVNULL)
            png[size] = out.read_bytes()
        icons = b''.join(chunk(kind, png[size]) for kind, size in SIZES.items())
    with destination.open('xb') as file:
        file.write(chunk('icns', icons))


if __name__ == '__main__':
    build_icon(Path(sys.argv[1]))
