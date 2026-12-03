// アプリのアイコンを作る: app\AirDeck.ico (16/32/48/64/128/256) と docs\images\icon.png (256)
//  デザイン: 紺の角丸の上に、黒いミニコンポ (MSX 側の画面と同じ青いレベルメーターと赤い PLAY ランプ)。
//  上から WiFi の電波。MSX AirFrame のアイコンと同じ作り (紺の角丸 + 電波) でそろえている。
//  32x32 のドット絵として描き (色は MSX の 512 色の範囲)、大きいサイズは整数倍に拡大する。
//  16x16 は専用に簡略化した図 (48 はその 3 倍)。
// ビルド: csc /r:System.Drawing.dll /out:build\MakeIcon.exe tools\MakeIcon.cs  実行: build\MakeIcon.exe .
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;

static class MakeIcon
{
    // MSX の 3bit レベル (0-7) から色を作る
    static readonly int[] Lv = { 0, 36, 73, 109, 146, 182, 219, 255 };
    static Color C(int r, int g, int b) { return Color.FromArgb(Lv[r], Lv[g], Lv[b]); }

    static readonly Color Clear = Color.Transparent;
    static readonly Color Bg = C(1, 1, 3);
    static readonly Color BodyHi = C(4, 4, 4), Body = C(1, 1, 1), BodyLo = C(0, 0, 0);
    static readonly Color Panel = C(0, 0, 1), BarOff = C(0, 1, 2), Bar = C(1, 3, 7), Peak = C(3, 7, 7);
    static readonly Color Play = C(7, 1, 0), Button = C(3, 3, 3), Knob = C(5, 5, 5), KnobHi = C(7, 7, 7);
    static readonly Color Wave = C(3, 6, 7);

    // WiFi の電波 (32x32 では x 8-23, y 1-7 / 16x16 では x 4-11, y 0-2)
    static readonly string[] Wifi32 =
    {
        "....########....",
        "..##........##..",
        ".#....####....#.",
        "....##....##....",
        "................",
        ".......##.......",
        ".......##.......",
    };
    static readonly string[] Wifi16 =
    {
        "..####..",
        ".#....#.",
        "...##...",
    };

    // レベルメーター 5 本の高さ (表示窓の高さ 9 のうち何段点くか) とピークの段
    static readonly int[] Level32 = { 4, 6, 8, 5, 3 };
    static readonly int[] Peak32 = { 6, 7, 9, 7, 5 };

    // 32x32 のドット (x, y は 0-31)
    static Color Px32(int x, int y)
    {
        if (!InRound(x, y, 32, 5)) return Clear;
        if (y >= 1 && y <= 7 && x >= 8 && x <= 23 && Wifi32[y - 1][x - 8] == '#') return Wave;
        // 本体 x 3-28, y 10-28
        if (x >= 3 && x <= 28 && y >= 10 && y <= 28)
        {
            if (y == 10) return BodyHi;
            if (x == 3) return y == 28 ? BodyLo : BodyHi;
            if (x == 28 || y == 28) return BodyLo;
            // 表示窓 x 5-26, y 12-22 (枠 1 + 中 9 段)
            if (x >= 5 && x <= 26 && y >= 12 && y <= 22)
            {
                if (x == 5 || x == 26 || y == 12 || y == 22) return BodyLo;
                // 棒: x 7-9, 11-13, 15-17, 19-21, 23-24 ... 幅 3 で 4 本 + 端は 2
                int bx = x - 7;
                if (bx < 0 || bx > 17 || bx % 4 == 3) return Panel;
                int i = bx / 4;
                int step = 22 - y;          // 下から 1-9 段
                if (step == Peak32[i]) return Peak;
                if (step <= Level32[i]) return Bar;
                return BarOff;
            }
            // 操作部 y 24-26: 赤い PLAY ランプ、ボタン 3 つ、右に音量つまみ
            if (y >= 24 && y <= 26)
            {
                if (x >= 6 && x <= 7 && y <= 25) return Play;
                if (y == 25 && (x == 10 || x == 11 || x == 13 || x == 14 || x == 16 || x == 17)) return Button;
                double dx = x - 24.0, dy = y - 25.0;
                if (dx * dx + dy * dy <= 2.3) return (dx < 0 && dy < 0) ? KnobHi : Knob;
            }
            return Body;
        }
        return Bg;
    }

    // 16x16 用 (細部を省いた図)
    static Color Px16(int x, int y)
    {
        if (!InRound(x, y, 16, 3)) return Clear;
        if (y <= 2 && x >= 4 && x <= 11 && Wifi16[y][x - 4] == '#') return Wave;
        if (x >= 1 && x <= 14 && y >= 4 && y <= 14)
        {
            if (y == 4 || x == 1) return y == 14 ? BodyLo : BodyHi;
            if (x == 14 || y == 14) return BodyLo;
            // 表示窓 x 3-12, y 6-11 (中 4 段)
            if (x >= 3 && x <= 12 && y >= 6 && y <= 11)
            {
                if (x == 3 || x == 12 || y == 6 || y == 11) return BodyLo;
                int bx = x - 4;                 // 0-7: 棒 3 本 (幅 2、すき間 1)
                if (bx % 3 == 2) return Panel;
                int i = bx / 3, step = 11 - y;  // 1-4
                int[] lv = { 2, 4, 3 };
                if (i > 2) return Panel;
                return step == lv[i] ? Peak : step < lv[i] ? Bar : BarOff;
            }
            if (y == 12 && x >= 3 && x <= 4) return Play;
            if (y == 12 && x >= 10 && x <= 11) return Knob;
            return Body;
        }
        return Bg;
    }

    static bool InRound(int x, int y, int n, int rad)
    {
        double cx = Math.Min(Math.Max(x + 0.5, rad), n - rad), cy = Math.Min(Math.Max(y + 0.5, rad), n - rad);
        double dx = x + 0.5 - cx, dy = y + 0.5 - cy;
        return dx * dx + dy * dy <= rad * rad;
    }

    static Bitmap Draw(int size)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        if (size == 16 || size == 48)
        {
            int k16 = size / 16;
            for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) bmp.SetPixel(x, y, Px16(x / k16, y / k16));
            return bmp;
        }
        int k = size / 32;
        for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) bmp.SetPixel(x, y, Px32(x / k, y / k));
        return bmp;
    }

    // ICO (16-64 は BMP 形式、128 と 256 は PNG 形式で格納)
    static void WriteIco(string path, int[] sizes)
    {
        var images = new byte[sizes.Length][];
        for (int i = 0; i < sizes.Length; i++)
            using (var b = Draw(sizes[i])) images[i] = sizes[i] >= 128 ? Png(b) : Dib(b);
        using (var w = new BinaryWriter(File.Create(path)))
        {
            w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
            int offset = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++)
            {
                w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i])); w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i]));
                w.Write((byte)0); w.Write((byte)0); w.Write((short)1); w.Write((short)32);
                w.Write(images[i].Length); w.Write(offset);
                offset += images[i].Length;
            }
            foreach (var im in images) w.Write(im);
        }
    }

    static byte[] Png(Bitmap b) { using (var ms = new MemoryStream()) { b.Save(ms, ImageFormat.Png); return ms.ToArray(); } }

    static byte[] Dib(Bitmap b)
    {
        int n = b.Width, maskStride = ((n + 31) / 32) * 4;
        using (var ms = new MemoryStream())
        using (var w = new BinaryWriter(ms))
        {
            w.Write(40); w.Write(n); w.Write(n * 2); w.Write((short)1); w.Write((short)32);
            w.Write(0); w.Write(n * n * 4 + maskStride * n); w.Write(0); w.Write(0); w.Write(0); w.Write(0);
            for (int y = n - 1; y >= 0; y--)
                for (int x = 0; x < n; x++) { var c = b.GetPixel(x, y); w.Write(c.B); w.Write(c.G); w.Write(c.R); w.Write(c.A); }
            for (int y = n - 1; y >= 0; y--)
            {
                var row = new byte[maskStride];
                for (int x = 0; x < n; x++) if (b.GetPixel(x, y).A == 0) row[x >> 3] |= (byte)(0x80 >> (x & 7));
                w.Write(row);
            }
            return ms.ToArray();
        }
    }

    static int Main(string[] args)
    {
        string root = args.Length > 0 ? args[0] : ".";
        Directory.CreateDirectory(Path.Combine(root, "build"));
        WriteIco(Path.Combine(root, "app", "AirDeck.ico"), new[] { 16, 32, 48, 64, 128, 256 });
        using (var b = Draw(256)) b.Save(Path.Combine(root, "docs", "images", "icon.png"), ImageFormat.Png);
        // 確認用: 各サイズを並べた画像
        using (var sheet = new Bitmap(16 + 32 + 48 + 64 + 128 + 256 + 70, 266))
        using (var g = Graphics.FromImage(sheet))
        {
            g.Clear(Color.FromArgb(235, 235, 240));
            int x = 5;
            foreach (int s in new[] { 256, 128, 64, 48, 32, 16 })
                using (var b = Draw(s)) { g.DrawImageUnscaled(b, x, 5); x += s + 10; }
            sheet.Save(Path.Combine(root, "build", "icon-sizes.png"), ImageFormat.Png);
        }
        Console.WriteLine("wrote app\\AirDeck.ico, docs\\images\\icon.png");
        return 0;
    }
}
