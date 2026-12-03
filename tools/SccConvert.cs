// VGM (SCC/K051649・K052539 + PSG/AY8910 + FM/YM2413) -> SCM (MSX 側プレイヤー用のフレーム単位書き込み列)
// Windows PowerShell 5.1 の Add-Type でコンパイルするため C# 5 の範囲で書く。
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Text;

public class ScmSong
{
    public byte[] Data;
    public int Frames;
    public int LoopFrame = -1;
    public string Title = "";           // 曲名 (GD3 の曲名、なければファイル名)
    public string Game = "";            // ゲーム名 (GD3)
    public string FullTitle { get { return Game.Length > 0 ? Game + " - " + Title : Title; } }
    public bool UsesScc;
    public bool UsesPsg;
    public bool UsesFm;                 // MSX-MUSIC (YM2413)
    public List<string> Warnings = new List<string>();
}

public static class SccConvert
{
    public const int HeaderSize = 96;   // SCM2。SCM1 (旧形式) は 48
    public const int TitleLen = 48;
    public const int GameLen = 32;
    public const int MaxSize = 0xFFFFF;     // 1MB 未満 (64KB を超える曲は MSX 側で読み足しながら演奏する)
    public const int RamSize = 0x10000;     // これ以下なら最初に全部読み込む

    // ループ位置 (ファイル先頭から)。なければ -1
    public static int LoopOffset(byte[] d)
    {
        int lo = d[6] | (d[7] << 8);
        if (lo == 0xFFFF) return -1;
        return HeaderSizeOf(d) == 48 ? lo : lo | ((d[11] >> 4) << 16);
    }

    public static int HeaderSizeOf(byte[] d)
    {
        if (d.Length >= 48 && d[0] == 'S' && d[1] == 'C' && d[2] == 'M')
        {
            if (d[3] == '1') return 48;
            if (d[3] == '2' && d.Length >= 96) return 96;
        }
        throw new Exception("SCM ファイルではありません");
    }
    const int RegCount = 0xE0;          // 00-8F: SCC, 90-9D: PSG R0-R13, A0-DF: FM (YM2413) R00-R3F
    const int PsgBase = 0x90;
    const int PsgEnd = 0x9E;
    const int PsgEnvShape = PsgBase + 13;
    const int FmBase = 0xA0;

    public static byte[] LoadVgmFile(string path)
    {
        byte[] raw = File.ReadAllBytes(path);
        if (raw.Length > 2 && raw[0] == 0x1F && raw[1] == 0x8B)
        {
            using (var ms = new MemoryStream(raw))
            using (var gz = new GZipStream(ms, CompressionMode.Decompress))
            using (var o = new MemoryStream())
            {
                gz.CopyTo(o);
                raw = o.ToArray();
            }
        }
        return raw;
    }

    static uint U32(byte[] b, int o)
    {
        if (o < 0 || o + 4 > b.Length) return 0;
        return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
    }

    class Write { public int Reg; public int Val; public Write(int r, int v) { Reg = r; Val = v; } }

    public static ScmSong FromVgm(byte[] v, string fallbackTitle, int rate)
    {
        if (U32(v, 0) != 0x206D6756) throw new Exception("VGM ファイルではありません");
        var song = new ScmSong();
        uint ver = U32(v, 8);
        int dataOfs = (ver >= 0x150 && U32(v, 0x34) != 0) ? 0x34 + (int)U32(v, 0x34) : 0x40;
        int loopOfs = U32(v, 0x1C) != 0 ? 0x1C + (int)U32(v, 0x1C) : -1;
        long totalSamples = U32(v, 0x18);
        uint ayClock = (ver >= 0x151 && dataOfs > 0x77) ? U32(v, 0x74) : 0;
        uint sccClock = (ver >= 0x161 && dataOfs > 0x9F) ? U32(v, 0x9C) : 0;
        uint fmClock = (ver >= 0x101) ? U32(v, 0x10) : 0;
        if (fmClock != 0)
        {
            uint c = fmClock & 0x3FFFFFFF;
            if (Math.Abs((double)c - 3579545) > 3579545 * 0.01)
                song.Warnings.Add(string.Format("FM 音源のクロックが MSX と違います ({0} Hz)。音程がずれます", c));
            if ((fmClock & 0x40000000) != 0) song.Warnings.Add("FM 音源 2 個目のデータは無視します");
        }

        if (ayClock != 0)
        {
            uint c = ayClock & 0x3FFFFFFF;
            if (Math.Abs((double)c - 1789773) > 1789773 * 0.01)
                song.Warnings.Add(string.Format("PSG のクロックが MSX と違います ({0} Hz)。音程がずれます", c));
            if ((ayClock & 0x40000000) != 0) song.Warnings.Add("PSG 2 個目のデータは無視します");
        }
        if (sccClock != 0)
        {
            uint c = sccClock & 0x3FFFFFFF;
            if (Math.Abs((double)c - 1789773) > 1789773 * 0.01 && Math.Abs((double)c - 3579545) > 3579545 * 0.01)
                song.Warnings.Add(string.Format("SCC のクロックが MSX と違います ({0} Hz)。音程がずれます", c));
            if ((sccClock & 0x40000000) != 0) song.Warnings.Add("SCC 2 個目のデータは無視します");
        }

        var frames = new List<List<Write>>();
        long sample = 0;
        int loopFrame = -1;
        int p = dataOfs;
        bool droppedCh5 = false;

        Action<int, int> add = (reg, val) =>
        {
            int f = (int)(sample * rate / 44100);
            while (frames.Count <= f) frames.Add(null);
            if (frames[f] == null) frames[f] = new List<Write>();
            frames[f].Add(new Write(reg, val & 0xFF));
        };

        while (p < v.Length)
        {
            if (loopOfs >= 0 && loopFrame < 0 && p >= loopOfs) loopFrame = (int)(sample * rate / 44100);
            int c = v[p];
            if (c == 0x66) break;
            if (c == 0x61) { sample += v[p + 1] | (v[p + 2] << 8); p += 3; }
            else if (c == 0x62) { sample += 735; p += 1; }
            else if (c == 0x63) { sample += 882; p += 1; }
            else if (c >= 0x70 && c <= 0x7F) { sample += (c & 15) + 1; p += 1; }
            else if (c >= 0x80 && c <= 0x8F) { sample += c & 15; p += 1; }
            else if (c == 0x67) { p += 7 + (int)U32(v, p + 3); }
            else if (c == 0x68) { p += 12; }
            else if (c == 0xA0)
            {
                int aa = v[p + 1], dd = v[p + 2];
                if ((aa & 0x80) == 0 && aa < 14)
                {
                    if (aa == 7) dd = (dd & 0x3F) | 0x80;   // MSX: ポートA入力/ポートB出力を保つ
                    add(PsgBase + aa, dd);
                    song.UsesPsg = true;
                }
                p += 3;
            }
            else if (c == 0x51)
            {
                int aa = v[p + 1], dd = v[p + 2];
                if (aa < 0x40) { add(FmBase + aa, dd); song.UsesFm = true; }
                p += 3;
            }
            else if (c == 0xD2)
            {
                int pp = v[p + 1], aa = v[p + 2], dd = v[p + 3];
                if ((pp & 0x80) == 0)
                {
                    switch (pp)
                    {
                        case 0: if (aa < 0x80) { add(aa, dd); song.UsesScc = true; } break;
                        case 1: if (aa < 10) { add(0x80 + aa, dd); song.UsesScc = true; } break;
                        case 2: if (aa < 5) { add(0x8A + aa, dd & 0x0F); song.UsesScc = true; } break;
                        case 3: add(0x8F, dd & 0x1F); song.UsesScc = true; break;
                        case 4: // SCC+ (K052539) の波形: ch5 (80h-9Fh) は互換モードでは ch4 と共有
                            if (aa < 0x80) { add(aa, dd); song.UsesScc = true; } else droppedCh5 = true;
                            break;
                        default: break; // テストレジスタは無視
                    }
                }
                p += 4;
            }
            else if (c >= 0x90 && c <= 0x95) { p += new int[] { 5, 5, 6, 11, 2, 5 }[c - 0x90]; }
            else if ((c >= 0x30 && c <= 0x3F) || c == 0x4F || c == 0x50) p += 2;
            else if ((c >= 0x40 && c <= 0x4E) || (c >= 0x51 && c <= 0x5F) || (c >= 0xA1 && c <= 0xBF)) p += 3;
            else if (c >= 0xC0 && c <= 0xDF) p += 4;
            else if (c >= 0xE0) p += 5;
            else throw new Exception(string.Format("未知の VGM コマンド {0:X2}h (位置 {1:X})", c, p));
        }
        if (droppedCh5) song.Warnings.Add("SCC+ の ch5 独自波形は ch4 と共有になります (SCC 互換モード)");
        if (!song.UsesScc && !song.UsesPsg && !song.UsesFm) throw new Exception("SCC / PSG / FM 音源を使っていない VGM です");

        int endFrame = Math.Max((int)(totalSamples * rate / 44100), frames.Count);
        if (endFrame < 1) endFrame = 1;
        if (loopFrame >= endFrame) loopFrame = -1;
        song.Frames = endFrame;
        song.LoopFrame = loopFrame;

        // ---- 書き込み列を作る ----
        var o = new List<byte>(new byte[HeaderSize]);
        int[] state = new int[RegCount];
        int[] emitted = new int[RegCount];
        for (int i = 0; i < RegCount; i++) { state[i] = -1; emitted[i] = -1; }
        int pending = 0;
        int loopOut = -1;

        Action flush = () =>
        {
            while (pending > 0)
            {
                if (pending <= 30) { o.Add((byte)(0xE0 + pending - 1)); pending = 0; }
                else { int n = Math.Min(pending, 255); o.Add(0xFE); o.Add((byte)n); pending -= n; }
            }
        };

        for (int f = 0; f < endFrame; f++)
        {
            var w = f < frames.Count ? frames[f] : null;
            int[] val = new int[RegCount];
            bool[] written = new bool[RegCount];
            for (int i = 0; i < RegCount; i++) val[i] = -1;
            if (w != null)
                foreach (var x in w) { val[x.Reg] = x.Val; written[x.Reg] = true; }

            bool isLoop = (f == loopFrame);
            var bytes = new List<byte>();
            for (int r = 0; r < PsgEnd; r++)        // SCC / PSG: フレーム内の最後の値だけ
            {
                int nv = written[r] ? val[r] : state[r];
                if (nv < 0) continue;
                bool emit;
                if (r == PsgEnvShape) emit = written[r];            // 書くたびにエンベロープが再始動する
                else if (isLoop) emit = true;                         // ループ先は全状態を書き直す
                else emit = written[r] && emitted[r] != nv;
                if (written[r]) state[r] = nv;
                if (!emit) continue;
                if (r < PsgBase) { bytes.Add((byte)r); bytes.Add((byte)nv); }
                else { bytes.Add((byte)r); bytes.Add((byte)nv); }
                emitted[r] = nv;
            }
            // FM: キーオフ -> キーオンの鳴らし直しが消えないよう、フレーム内の順番を保つ
            if (isLoop)
                for (int r = FmBase; r < RegCount; r++)
                    if (state[r] >= 0) { bytes.Add((byte)r); bytes.Add((byte)state[r]); emitted[r] = state[r]; }
            if (w != null)
                foreach (var x in w)
                {
                    if (x.Reg < FmBase) continue;
                    state[x.Reg] = x.Val;
                    if (emitted[x.Reg] == x.Val) continue;   // 同じ値の書き直しは音に影響しない
                    bytes.Add((byte)x.Reg); bytes.Add((byte)x.Val);
                    emitted[x.Reg] = x.Val;
                }

            if (isLoop) { flush(); loopOut = o.Count; }
            if (bytes.Count > 0) { flush(); o.AddRange(bytes); }
            pending++;
        }
        flush();
        o.Add(0xFF);

        byte[] d = o.ToArray();
        if (d.Length > MaxSize)
            throw new Exception(string.Format("変換後 {0} バイトで、上限 ({1} バイト) を超えています", d.Length, MaxSize));

        string track, game;
        GetGd3(v, out track, out game);
        song.Title = track.Trim().Length > 0 ? track : (fallbackTitle ?? "");
        song.Game = game;
        WriteHeader(d, loopOut, (song.UsesPsg ? 1 : 0) | (song.UsesScc ? 2 : 0) | (song.UsesFm ? 4 : 0), rate, song.Title, song.Game, endFrame, loopFrame);
        song.Data = d;
        return song;
    }

    // +12 曲の長さ (フレーム, 16bit, 上限 65535)  +14 ループ開始フレーム (FFFFh=なし)
    // +16 曲名 48 文字  +64 ゲーム名 32 文字  +96 データ
    public static void WriteHeader(byte[] d, int loopOut, int flags, int rate, string title, string game, int frames, int loopFrame)
    {
        int fr = Math.Min(frames, 0xFFFF);
        d[12] = (byte)(fr & 0xFF); d[13] = (byte)(fr >> 8);
        int lf = (loopFrame < 0 || loopFrame > 0xFFFE) ? 0xFFFF : loopFrame;
        d[14] = (byte)(lf & 0xFF); d[15] = (byte)(lf >> 8);
        d[0] = (byte)'S'; d[1] = (byte)'C'; d[2] = (byte)'M'; d[3] = (byte)'2';
        // +4 サイズ下位 16bit、+6 ループ位置下位 16bit (FFFFh=なし)、+11 下位 4bit=サイズ上位、上位 4bit=ループ位置上位
        d[4] = (byte)(d.Length & 0xFF); d[5] = (byte)((d.Length >> 8) & 0xFF);
        int lp = loopOut < 0 ? 0xFFFF : (loopOut & 0xFFFF);
        d[6] = (byte)(lp & 0xFF); d[7] = (byte)(lp >> 8);
        d[11] = (byte)(((d.Length >> 16) & 0x0F) | (loopOut < 0 ? 0 : ((loopOut >> 16) & 0x0F) << 4));
        d[8] = (byte)flags;
        d[9] = (byte)rate;
        byte sum = 0;
        for (int i = HeaderSize; i < d.Length; i++) sum += d[i];
        d[10] = sum;
        Array.Copy(AsciiText(title, TitleLen), 0, d, 16, TitleLen);
        Array.Copy(AsciiText(game, GameLen), 0, d, 64, GameLen);
    }

    // MSX の画面で出せる ASCII だけにして len バイトに詰める
    public static byte[] AsciiText(string s, int len)
    {
        var b = new byte[len];
        int n = 0;
        foreach (char ch in (s ?? "").Trim())
        {
            if (n >= len) break;
            b[n++] = (byte)((ch >= 0x20 && ch < 0x7F) ? ch : '?');
        }
        return b;
    }

    static void GetGd3(byte[] v, out string track, out string game)
    {
        track = ""; game = "";
        uint rel = U32(v, 0x14);
        if (rel == 0) return;
        int g = 0x14 + (int)rel;
        if (U32(v, g) != 0x20336447) return;        // "Gd3 "
        int p = g + 12;
        var strs = new List<string>();
        while (strs.Count < 4 && p + 1 < v.Length)
        {
            var sb = new StringBuilder();
            while (p + 1 < v.Length)
            {
                char ch = (char)(v[p] | (v[p + 1] << 8));
                p += 2;
                if (ch == 0) break;
                sb.Append(ch);
            }
            strs.Add(sb.ToString());
        }
        // 0:曲名(英) 1:曲名(日) 2:ゲーム名(英) 3:ゲーム名(日)
        track = strs.Count > 0 ? strs[0] : "";
        game = strs.Count > 2 ? strs[2] : "";
    }

    // SCM の長さ (フレーム) とループ開始フレームを数える。ループなしは loopFrame = -1
    public static void MeasureScm(byte[] d, out int frames, out int loopFrame)
    {
        int p = HeaderSizeOf(d);
        int loop = LoopOffset(d);
        frames = 0;
        loopFrame = -1;
        while (p < d.Length)
        {
            if (p == loop) loopFrame = frames;
            int c = d[p++];
            if (c < PsgEnd || (c >= FmBase && c < RegCount)) p++;
            else if (c >= 0xE0 && c <= 0xFD) frames += c - 0xDF;
            else if (c == 0xFE) frames += d[p++];
            else if (c == 0xFF) return;
            else throw new Exception("不正なデータ " + c.ToString("X2"));
        }
    }

    // 表示用の "ゲーム名 - 曲名" (SCM1 は曲名欄そのまま)
    public static string ScmTitle(byte[] d)
    {
        int h = HeaderSizeOf(d);
        string title = ReadText(d, 16, h == 48 ? 32 : TitleLen);
        string game = h == 48 ? "" : ReadText(d, 64, GameLen);
        return game.Length > 0 ? game + " - " + title : title;
    }

    // 曲名とゲーム名を別々に (SCM1 はゲーム名なし)
    public static void ScmParts(byte[] d, out string track, out string game)
    {
        int h = HeaderSizeOf(d);
        track = ReadText(d, 16, h == 48 ? 32 : TitleLen);
        game = h == 48 ? "" : ReadText(d, 64, GameLen);
    }

    static string ReadText(byte[] d, int ofs, int len)
    {
        int n = 0;
        while (n < len && d[ofs + n] != 0) n++;
        return Encoding.ASCII.GetString(d, ofs, n).Trim();
    }

    // 検証用: SCM を MSX 側と同じ手順で解釈し、各フレーム終了時のレジスタ状態を返す
    public static List<int[]> Simulate(byte[] d, int maxFrames)
    {
        var result = new List<int[]>();
        int[] reg = new int[RegCount];
        for (int i = 0; i < RegCount; i++) reg[i] = -1;
        int loop = LoopOffset(d);
        int p = HeaderSizeOf(d);
        int wait = 0;
        while (result.Count < maxFrames)
        {
            if (wait > 0) { wait--; result.Add((int[])reg.Clone()); continue; }
            while (true)
            {
                int c = d[p++];
                if (c < 0x90) { reg[c] = d[p++]; }
                else if (c < PsgEnd) { reg[c] = d[p++]; }
                else if (c >= FmBase && c < RegCount) { reg[c] = d[p++]; }
                else if (c >= 0xE0 && c <= 0xFD) { wait = c - 0xE0; break; }
                else if (c == 0xFE) { wait = d[p++] - 1; break; }
                else if (c == 0xFF) { if (loop < 0) return result; p = loop; }
                else throw new Exception("不正なデータ " + c.ToString("X2"));
            }
            result.Add((int[])reg.Clone());
        }
        return result;
    }
}
