# Same options as lib/anki/media.dart SentenceClipper, through the desktop libmpv: run with ../kagayaku/.venv/Scripts/python.exe tools/mpv_cliptest.py in.mkv out.wav
# Same options SentenceClipper sets, through the desktop app's libmpv, on a local test file.
import os, sys, time, struct, threading
os.environ['PATH'] = r'C:\Users\User\Documents\repositories\kagayaku\resources\bin' + os.pathsep + os.environ['PATH']
os.add_dll_directory(r'C:\Users\User\Documents\repositories\kagayaku\resources\bin')
import mpv

src = sys.argv[1]
out = sys.argv[2]
if os.path.exists(out):
    os.remove(out)
p = mpv.MPV(log_handler=lambda l, c, m: print('mpv', l, c, m.strip()), loglevel='warn')
done = threading.Event()

p['keep-open'] = 'yes'
p['idle'] = 'yes'
@p.property_observer('eof-reached')
def _(name, v):
    print('eof-reached', v)
    if v: done.set()

props = {
    'vid': 'no', 'sid': 'no', 'ao': 'pcm', 'ao-pcm-file': out, 'ao-pcm-waveheader': 'yes',
    'audio-channels': 'mono', 'audio-samplerate': '24000', 'audio-format': 's16', 'volume': '100',
    'start': '12.345', 'end': '17.845', 'aid': 'auto',
}
for k, v in props.items():
    p[k] = v
t = time.time()
p.play(src)
done.wait(60)
mid = time.time() - t
p.terminate()
total = time.time() - t
d = open(out, 'rb').read()
print('bytes', len(d), 'eof after %.2fs, terminated after %.2fs' % (mid, total))
print('riff size', struct.unpack('<I', d[4:8])[0], 'expected', len(d) - 8)
fmt = struct.unpack('<HHIIHH', d[20:36])
print('fmt (format, channels, rate, byterate, align, bits):', fmt)
i = d.find(b'data')
print('data size field', struct.unpack('<I', d[i + 4:i + 8])[0], 'actual', len(d) - i - 8,
      'seconds', (len(d) - i - 8) / 2 / 24000)
