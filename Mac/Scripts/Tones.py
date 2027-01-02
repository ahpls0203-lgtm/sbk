"""言漾双端提示音。只处理构建资源，不打开声音设备。"""
import argparse
import math
import struct
import wave
from pathlib import Path

# 起点、时长、起音频率、落音频率、相对振幅。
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
# 起点、时长、频率、相位、振幅。错开起音和收音，低声部先退，避免长时间共用同一基频和整数泛音。
opening = [(0,.162,174.6,.03,.37),(.005,.223,259.8,.33,.57),
           (.013,.286,394.4,.54,.47),(.026,.304,441.1,.09,.31),(.042,.289,587.5,.76,.16)]
chords = {
    'start': opening,
    'local': [(0,.080,348.9,.18,.30)] + [(t+.035,*part) for t,*part in opening],
    'check': [(0,.191,219.8,.09,.36),(.008,.233,331.2,.40,.52),(.020,.245,493.9,.67,.34)]
}
rate = 44100
def pad(t, duration, frequency, offset, gain):
    if t < 0 or t >= duration:
        return 0
    rise = math.sin(math.pi/2 * min(1,t/min(.032,duration*.18)))**2
    tail = math.cos(t/duration*math.pi/2)**2
    phase = math.tau*(frequency*t+offset)
    body = math.sin(phase) + .14*math.sin(phase + math.tau*2.6*t + .7)
    # 两次很轻的散射拖尾，作用于合成声本身，不处理任何人声。
    air = 0
    for delay, amount in ((.023,.115),(.047,.061)):
        if t > delay:
            air += amount*(1-math.exp(-(t-delay)/.014))*math.sin(phase-math.tau*frequency*delay)
    return rise*tail*gain*(body+air)

def component(t, duration, start, end, gain, opening):
    if t < 0 or t >= duration:
        return 0
    if opening:
        # 保持手机端既有轻铃，不跟随 Mac 听感调整。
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

def synthesize(name, mac):
    chord = mac and name in chords
    notes = chords[name] if chord else tones[name]
    frames = round(rate * max(n[0]+n[1] for n in notes))
    if chord:
        samples = [sum(pad(i/rate-n[0],*n[1:]) for n in notes) for i in range(frames)]
    else:
        opening = name in ('start','local')
        samples = [sum(component(i/rate-n[0],*n[1:],opening) for n in notes) for i in range(frames)]
    peak = max(map(abs,samples))
    scale = .129/peak if chord else .183/max(peak,.65)
    return [round(v*scale*32767) for v in samples]

def write_pcm(file, pcm):
    with wave.open(file,'wb') as out:
        out.setparams((1,2,rate,0,'NONE',''))
        out.writeframes(struct.pack('<%dh'%len(pcm),*pcm))

def render(name, mac, folder):
    pcm = synthesize(name,mac)
    assert pcm[0] == pcm[-1] == 0 and 3700 < max(map(abs,pcm)) < 6300
    if mac and name == 'failed':
        # 原合成母带先完整过峰值和首尾门禁，再做播放增益，不改变时长或 Android 选音。
        pcm = [round(v*10**(-6.5/20)) for v in pcm]
        assert pcm[0] == pcm[-1] == 0 and 1750 < max(map(abs,pcm)) < 3000
    write_pcm(str(folder/(name+'.wav')),pcm)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--mac',action='store_true',help='使用 Mac 和声')
    parser.add_argument('--audition',action='store_true',help='只导出三段试听，不覆盖已有文件')
    parser.add_argument('folder',type=Path)
    args = parser.parse_args()
    folder = args.folder
    folder.mkdir(parents=True,exist_ok=True)
    if args.audition:
        for name in chords:
            with (folder/(name+'.wav')).open('xb') as file:
                write_pcm(file,synthesize(name,args.mac))
    else:
        for name in tones:
            render(name,args.mac,folder)
