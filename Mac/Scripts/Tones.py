"""声笔双端共用的短提示音。只合成 PCM 文件，不打开任何声音设备。"""
import math
import struct
import sys
import wave
from pathlib import Path

# 起点、时长、起音频率、落音频率、相对振幅。开录用单次上扬，回执用不同音程和节奏。
tones = {
    'start':    [(0,.259,253,257,.95)],
    'local':    [(0,.078,305,290,.44),(.054,.224,225,229,.88)],
    'verified': [(0,.141,261,293,.76),(.074,.184,343,371,.82)],
    'copied':   [(0,.103,295,295,.79),(.153,.108,295,295,.79)],
    'check':    [(0,.124,312,291,.79),(.127,.159,263,241,.75)],
    'failed':   [(0,.275,334,194,.92),(.118,.157,210,174,.36)],
    'network':  [(0,.099,311,282,.74),(.118,.096,278,251,.74),(.236,.125,246,213,.77)],
    'cancel':   [(0,.153,238,186,.62)]
}
rate = 44100
def component(t, duration, start, end, gain, opening):
    if t < 0 or t >= duration:
        return 0
    if opening:
        # 轻铃的低频快速衰减，主要泛音错开整数倍，降低扬声器回录被识别成鼻音的风险。
        phase = math.tau * (end*t + (start-end)*.034*(1-math.exp(-t/.034)))
        rise = (1-math.exp(-t/.0038))**2
        tail = math.cos(t/duration*math.pi/2)**1.45
        body = (.49*math.sin(phase)*math.exp(-t/.05) + .66*math.sin(2.11*phase) +
                .32*math.sin(2.74*phase)*math.exp(-t/.13) + .12*math.sin(4.8*phase)*math.exp(-t/.03))
        air = .056*math.sin(4.91*phase + 1.5*math.sin(7.7*phase)) * math.exp(-t/.018)
        return gain*rise*tail*(body+air)
    # 低频底座与二次谐波共振，轻微失谐产生柔和拍频。空气层只在起音短暂出现。
    phase = math.tau * (end*t + (start-end)*.066*(1-math.exp(-t/.066)))
    rise = (1-math.exp(-t/.008))**2
    tail = math.cos(t/duration*math.pi/2)**1.65
    body = .70*math.sin(phase) + .55*math.sin(2*phase) + .17*math.sin(2*phase+math.tau*3.7*t)
    air = .043*math.sin(4.91*phase + 1.5*math.sin(7.7*phase)) * math.exp(-t/.026)
    return gain*rise*tail*(body+air)

def render(name, notes, folder):
    frames = round(rate * max(n[0]+n[1] for n in notes))
    opening = name in ('start','local')
    samples = [sum(component(i/rate-n[0],*n[1:],opening) for n in notes) for i in range(frames)]
    peak = max(map(abs,samples))
    scale = .183/max(peak,.65)
    pcm = [round(v*scale*32767) for v in samples]
    assert pcm[0] == pcm[-1] == 0 and 3700 < max(map(abs,pcm)) < 6300
    with wave.open(str(folder/(name+'.wav')),'wb') as out:
        out.setparams((1,2,rate,0,'NONE',''))
        out.writeframes(struct.pack('<%dh'%frames,*pcm))

if __name__ == '__main__':
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True,exist_ok=True)
    for name,notes in tones.items():
        render(name,notes,folder)
