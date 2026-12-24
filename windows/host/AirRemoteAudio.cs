using System;

public static class AirRemoteAudio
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

    // 连续解码板端 16 kHz IMA ADPCM，再按 3:2 插值为 24 kHz 单声道 PCM16。
    public static byte[] Decode(byte[] frames)
    {
        int predictor = 0;
        int index = 0;
        long energy = 0;
        short[] samples = new short[frames.Length * 2];
        short[] output = new short[frames.Length * 3];
        byte[] pcm = new byte[output.Length * 2];

        if (frames.Length < 800 || frames.Length > 480000 || frames.Length % 160 != 0)
        {
            throw new ArgumentException("Invalid recording length");
        }
        for (int i = 0; i < frames.Length; i++)
        {
            int a = Sample(frames[i] >> 4, ref predictor, ref index);
            int b = Sample(frames[i] & 15, ref predictor, ref index);

            samples[2 * i] = (short)a;
            samples[2 * i + 1] = (short)b;
            energy += (long)a * a + (long)b * b;
        }
        if (energy < 900L * samples.Length)
        {
            throw new ArgumentException("No audible speech");
        }
        for (int i = 0; i < frames.Length; i++)
        {
            int a = samples[2 * i];
            int b = samples[2 * i + 1];
            int c = i + 1 < frames.Length ? samples[2 * i + 2] : b;

            output[3 * i] = (short)a;
            output[3 * i + 1] = (short)((a + 2 * b) / 3);
            output[3 * i + 2] = (short)((2 * b + c) / 3);
        }
        Buffer.BlockCopy(output, 0, pcm, 0, pcm.Length);

        return pcm;
    }
}
