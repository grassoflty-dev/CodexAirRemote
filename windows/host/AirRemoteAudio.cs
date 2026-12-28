using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Threading;

public sealed class AirRemoteAudio : IDisposable
{
    private static readonly int[] Steps =
    {
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
        598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878,
        2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
        6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767
    };
    private static readonly int[] Changes = {-1, -1, -1, -1, 2, 4, 6, 8};

    private static short Sample(int code, ref int predictor, ref int index)
    {
        int step = Steps[index];
        int delta = step >> 3;

        if ((code & 4) != 0)
        {
            delta += step;
        }
        if ((code & 2) != 0)
        {
            delta += step >> 1;
        }
        if ((code & 1) != 0)
        {
            delta += step >> 2;
        }
        predictor += (code & 8) != 0 ? -delta : delta;
        predictor = Math.Max(short.MinValue, Math.Min(short.MaxValue, predictor));
        index = Math.Max(0, Math.Min(88, index + Changes[code & 7]));

        return (short)predictor;
    }

    private readonly BlockingCollection<byte[]> frames = new BlockingCollection<byte[]>(3000);
    private int predictor;
    private int index;
    private long energy;
    private int count;

    public void AddFrame(byte[] frame)
    {
        frames.Add(frame);
    }

    public void Complete()
    {
        frames.CompleteAdding();
    }

    public void Dispose()
    {
        frames.Dispose();
    }

    // 每五帧输出一块，跨块保留预测器和最后一个采样点，避免插值断点。
    public IEnumerable<byte[]> GetPcm(CancellationToken cancellation)
    {
        short[] samples = new short[2002];
        int used = 0;
        int blocks = 0;

        foreach (byte[] frame in frames.GetConsumingEnumerable(cancellation))
        {
            foreach (byte value in frame)
            {
                samples[used++] = Sample(value >> 4, ref predictor, ref index);
                samples[used++] = Sample(value & 15, ref predictor, ref index);
            }
            if (++blocks == 5)
            {
                yield return ConvertSamples(samples, used - 2);
                samples[0] = samples[used - 2];
                samples[1] = samples[used - 1];
                used = 2;
                blocks = 0;
            }
        }
        if (used > 0)
        {
            samples[used] = samples[used - 1];
            yield return ConvertSamples(samples, used);
        }
        if (count < 1600 || energy < 900L * count)
        {
            throw new ArgumentException("录音太轻或数据无效，请靠近开发板麦克风重新录制。");
        }
    }

    private byte[] ConvertSamples(short[] samples, int length)
    {
        short[] output = new short[length * 3 / 2];
        byte[] pcm = new byte[output.Length * 2];

        for (int i = 0; i < length; i += 2)
        {
            int a = samples[i];
            int b = samples[i + 1];
            int c = samples[i + 2];
            int offset = i * 3 / 2;

            energy += (long)a * a + (long)b * b;
            output[offset] = (short)a;
            output[offset + 1] = (short)((a + 2 * b) / 3);
            output[offset + 2] = (short)((2 * b + c) / 3);
        }
        count += length;
        Buffer.BlockCopy(output, 0, pcm, 0, pcm.Length);

        return pcm;
    }
}
