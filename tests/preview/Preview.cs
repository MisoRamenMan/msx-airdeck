// AIRDECK.BIN の画面処理を Z80 エミュレータで動かし、VRAM を PNG に描き出す。
//  usage: Preview.exe <AIRDECK.BIN> <airdeck.sym> <出力フォルダ>
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

public static class Preview
{
    static Z80 cpu = new Z80();
    static byte[] vram = new byte[0x4000];
    static int vaddr, latch = -1, palIdx, palByte;
    static byte[] vreg = new byte[64];
    static int[] pal = new int[16];
    static byte ppiA8;
    static Dictionary<string, int> sym = new Dictionary<string, int>();
    static int[] fm = new int[64]; static int fmSel;
    static int RegGot(int r, int[] psg) { return r < 0x90 ? cpu.Mem[0x9800 + r] : r < 0x9E ? psg[r - 0x90] : fm[r - 0xA0]; }
    static StringBuilder console = new StringBuilder();
    const ushort Sentinel = 0xFFFE;

    public static int Main(string[] args)
    {
        byte[] bin = File.ReadAllBytes(args[0]);
        foreach (var line in File.ReadAllLines(args[1]))
        {
            var m = Regex.Match(line, @"^(\S+?):?\s+EQU\s+0x([0-9A-Fa-f]+)");
            if (m.Success) sym[m.Groups[1].Value] = Convert.ToInt32(m.Groups[2].Value, 16);
        }
        string outDir = args[2];
        int start = bin[1] | bin[2] << 8;
        Array.Copy(bin, 7, cpu.Mem, start, bin.Length - 7);
        MakeFont(0x1BBF);
        cpu.Mem[0x0004] = 0xBF; cpu.Mem[0x0005] = 0x1B;
        cpu.Mem[0x002D] = 2;          // MSX2+
        cpu.Mem[0xFB20] = 1;          // HOKVLD: EXTBIO がある (TCP/IP UNAPI で IP を調べる)
        int[] defPal = { 0x000, 0x000, 0x161, 0x373, 0x117, 0x237, 0x511, 0x267, 0x711, 0x733, 0x661, 0x664, 0x141, 0x625, 0x555, 0x777 };
        for (int i = 0; i < 16; i++) pal[i] = defPal[i];

        cpu.In = p => p == 0xA8 ? ppiA8 : (byte)0xFF;
        cpu.Out = OutPort;
        cpu.Trap = Bios;
        cpu.SP = 0xF000;

        // 検出結果の代わり
        Set("scc_slot", 2); Set("scc_type", 7); Set("ram_base", 0); Set("scc_ok", 1);
        Call("gfx_init");
        Call("draw_static");
        cpu.A = 2; Call("set_meter_layout");
        cpu.HL = (ushort)S("st_wait"); cpu.A = 20; Call("set_status");
        Call("ip_get");               // ESERAMair の IP (TCP/IP UNAPI) -> 待っている間の曲名の行
        { string ip = Encoding.ASCII.GetString(cpu.Mem, S("ipline"), 21); if (ip != "ESERAMAIR 192.168.1.9") throw new Exception("ipline = " + ip); Console.WriteLine("ip line: " + ip + " ok"); }
        Call("clear_song_info");
        for (int c = 0; c < 8; c++) { for (int k = 0; k < 5; k++) cpu.Mem[S("meter_st") + c * 5 + k] = 0; cpu.Mem[S("meter_st") + c * 5 + 3] = 0xFF; }
        Call("meter_update");
        Render(Path.Combine(outDir, "preview-idle.png"));

        // 再生中の状態を作る
        WriteStr("title", "Bio Hazard Snatcher (Part B) - Extended Version", 49); WriteStr("game", "Snatcher", 33);
        WriteStr("fnbuf", "AD0034.SCM", 13);
        Set("hdr_flags", 3); Set16("loop_off", 0x1234); Set16("song_frames", 58590);
        Call("show_song_info");
        cpu.HL = (ushort)S("st_playing"); cpu.A = 21; Call("set_status");
        cpu.A = 15; Call("led_play");
        Set("playing", 1); Set16("play_count", 4530); Set16("last_secs", 0xFFFF);
        Call("time_update");
        byte[] vol = { 15, 12, 9, 6, 13 };
        for (int i = 0; i < 5; i++) Set("sh_vol", vol[i], i);
        Set("sh_en", 0x1F); Set("sh_pvol", 14, 0); Set("sh_pvol", 9, 1); Set("sh_pvol", 0x10, 2); Set("sh_mix", 0xB8);
        for (int k = 0; k < 6; k++) { Set("sh_trig", 0xFF); Call("meter_update"); }
        Set("sh_vol", 4, 0); Set("sh_vol", 2, 3); Set("sh_pvol", 5, 0);
        for (int k = 0; k < 20; k++) Call("meter_update");
        Render(Path.Combine(outDir, "preview-play.png"));
        for (int k = 0; k < 120 + 10 * 12; k++) Call("marquee_tick");   // 2 秒止まった後 12 文字流れる
        Render(Path.Combine(outDir, "preview-scroll.png"));
        // FM の曲: メーターは F1-F9
        Set("hdr_flags", 5); cpu.A = 5; Call("set_meter_layout");
        WriteStr("title", "Opening Theme", 49); WriteStr("game", "FM Sound Demo", 33); Call("show_song_info");
        int[] fv = { 0x30, 0x22, 0x14, 0x26, 0x18, 0x2A, 0x1C, 0x2E, 0x10 };
        for (int c = 0; c < 9; c++) { Set("sh_fvol", fv[c], c); Set("sh_fkey", c == 7 ? 0 : 0x10, c); }
        for (int k = 0; k < 6; k++) { Set16("sh_ftrig", 0x1FF); Call("meter_update"); }
        Render(Path.Combine(outDir, "preview-fm.png"));

        Console.WriteLine("vreg1=" + vreg[1].ToString("X2") + " cycles=" + cpu.Cycles + " console=" + console.ToString().Replace("\r\n", "|"));
        int rc = args.Length > 3 ? PlayTest(args[3]) : 0;
        if (rc == 0 && args.Length > 4) rc = StreamTest(args[4], args[3]);
        if (rc == 0 && DeskTest() != 0) rc = 1;
        if (rc == 0 && NoCartTest(outDir) != 0) rc = 1;
        if (rc == 0 && args.Length > 4 && RamTest(args[4], args[3], outDir) != 0) rc = 1;
        return rc;
    }

    // ---------------------------------------------------------------------------
    // 読み足し方式の検証: カートの RAM (バンク切り替え) と BDOS のファイル読み込みを真似て、
    // AIRDECK.REQ を受け取るところから、64KB を超える曲を最後まで演奏してループに入るまで動かす。
    // 一定間隔でわざと壊れたデータを返し、2 回読みの照合で弾けるかも確かめる。
    // ---------------------------------------------------------------------------
    static byte[] cartRam = new byte[0x20000];
    static int cartMode, cartBank0;
    static Dictionary<string, byte[]> files = new Dictionary<string, byte[]>();
    static int dta, bdosReads, corruptEvery = 37, corrupted;

    static int StreamTest(string bigPath, string smallPath)
    {
        byte[] big = File.ReadAllBytes(bigPath);
        byte[] small = File.ReadAllBytes(smallPath);
        files["AD0001.SCM"] = big;
        files["AD0002.SCM"] = small;
        cpu.ReadHook = a => (a >= 0x4000 && a < 0x6000) ? cartRam[(cartBank0 & 0x0F) * 0x2000 + (a - 0x4000)] : cpu.Mem[a];
        cpu.WriteHook = (a, v) =>
        {
            if (a == 0xBFFE || a == 0xBFFF) { cartMode = v; return; }
            if (a >= 0x4000 && a < 0x6000)
            {
                if ((cartMode & 1) != 0) cartRam[(cartBank0 & 0x0F) * 0x2000 + (a - 0x4000)] = v;
                else if ((a & 0x1800) == 0x1000) cartBank0 = v;
                return;
            }
            cpu.Mem[a] = v;
        };
        int[] psg = new int[16]; for (int i = 0; i < 16; i++) psg[i] = -1;
        int psgSel = 0;
        cpu.Out = (p, v) => { if (p == 0xA0) psgSel = v & 15; else if (p == 0xA1) psg[psgSel] = v; else OutPort(p, v); };
        cpu.Mem[S("old_hook")] = 0xC9;          // 元のフックの代わり (RET)
        for (int i = 0x9800; i < 0x98A0; i++) cpu.Mem[i] = 0xFF;
        Set("ram_base", 0); Set("scc_ok", 1); Set("playing", 0); Set("st_mode", 0); Set("st_fail", 0); Set("lastlen", 0);

        if (!Request("AIRDECK 1 PLAY AD0001.SCM")) return 1;
        Console.WriteLine(string.Format("StreamTest: st_mode={0} playing={1} status reads={2}", cpu.Mem[S("st_mode")], cpu.Mem[S("playing")], bdosReads));
        if (cpu.Mem[S("st_mode")] != 1 || cpu.Mem[S("playing")] != 1) { Console.WriteLine("StreamTest: did not start streaming"); return 1; }

        int loopFrame; int frames;
        SccConvert.MeasureScm(big, out frames, out loopFrame);
        int total = frames + 900;                // 最後まで演奏して、ループに入ってからもしばらく
        var sim = SccConvert.Simulate(big, total);
        int bad = 0, minFree = int.MaxValue;
        for (int f = 0; f < sim.Count; f++)
        {
            Call("irq_handler");
            Call("stream_fill");
            if (cpu.Mem[S("st_fail")] != 0) { Console.WriteLine("StreamTest: st_fail at frame " + f); return 1; }
            int[] e = sim[f];
            for (int r = 0; r < 0xE0; r++)
            {
                if (e[r] < 0 || r == 0x9E || r == 0x9F) continue;
                int got = RegGot(r, psg);
                if (got != e[r]) { if (bad < 5) Console.WriteLine(string.Format("frame {0} reg {1:X2}: expected {2} got {3}", f, r, e[r], got)); bad++; }
            }
            if ((f & 63) == 0) { Call("ring_used"); int used = cpu.HL; minFree = Math.Min(minFree, used); }
        }
        Console.WriteLine(string.Format("StreamTest: {0} frames (song {1}, loop from {2}), mismatches={3}, chunk reads={4}, corrupted reads injected={5}, min buffered={6}",
            sim.Count, frames, loopFrame, bad, bdosReads, corrupted, minFree));
        if (bad != 0) return 1;

        // 続けて 64KB 以下の曲 (一括読み込み) に切り替えられるか
        corruptEvery = 0;
        if (!Request("AIRDECK 2 PLAY AD0002.SCM")) return 1;
        Console.WriteLine(string.Format("StreamTest: switched to small song: st_mode={0} playing={1}", cpu.Mem[S("st_mode")], cpu.Mem[S("playing")]));
        if (cpu.Mem[S("st_mode")] != 0 || cpu.Mem[S("playing")] != 1) return 1;
        var sim2 = SccConvert.Simulate(small, 300);
        for (int f = 0; f < sim2.Count; f++)
        {
            Call("irq_handler");
            for (int r = 0; r < 0x90; r++) if (sim2[f][r] >= 0 && cpu.Mem[0x9800 + r] != sim2[f][r]) bad++;
        }
        Console.WriteLine("StreamTest: small song mismatches=" + bad);
        // 起動直後に残っていた AIRDECK.REQ は実行しない。その後に書かれた依頼だけ実行する
        Call("halt_song"); Set("st_mode", 0); Set("lastlen", 0); Set("boot_poll", 1);
        files["AIRDECK.REQ"] = Encoding.ASCII.GetBytes("AIRDECK 9 PLAY AD0002.SCM\r\n");
        Call("poll");
        int afterBoot = cpu.Mem[S("playing")];
        files["AIRDECK.REQ"] = Encoding.ASCII.GetBytes("AIRDECK 10 PLAY AD0002.SCM\r\n");
        Call("poll");
        int afterNew = cpu.Mem[S("playing")];
        Console.WriteLine(string.Format("BootTest: playing after boot poll={0} (expect 0), after new request={1} (expect 1)", afterBoot, afterNew));
        if (afterBoot != 0 || afterNew != 1) bad++;

        return bad == 0 ? 0 : 1;
    }

    // SCC カートが無いとき: 起動して画面に「NO SCC CART」、PLAY は読み込まずに状態欄で知らせる (演奏しない)
    static int NoCartTest(string outDir)
    {
        int bad = 0;
        foreach (int err in new[] { 1, 2 })     // 1 = SCCE_NONE, 2 = SCCE_NORAM
        {
            Set("scc_ok", 0); Set("scc_err", err); Set("playing", 0); Set("st_mode", 0); Set("lastlen", 0);
            Call("draw_static");
            cpu.HL = (ushort)S("st_wait"); cpu.A = 20; Call("set_status");
            int reads = bdosReads;
            files["AD0002.SCM"] = new byte[16];
            Request("AIRDECK 5 PLAY AD0002.SCM");
            bool ok = cpu.Mem[S("playing")] == 0 && bdosReads == reads && cpu.Mem[S("lastlen")] == cpu.Mem[S("reqlen")];
            Console.WriteLine(string.Format("NoCartTest: scc_err={0}: playing={1} file reads={2} request done={3} {4}",
                err, cpu.Mem[S("playing")], bdosReads - reads, cpu.Mem[S("lastlen")] == cpu.Mem[S("reqlen")], ok ? "ok" : "FAIL"));
            if (!ok) bad++;
            Render(Path.Combine(outDir, err == 1 ? "preview-nocart.png" : "preview-noram.png"));
        }
        Set("scc_ok", 1);
        return bad;
    }

    // ---------------------------------------------------------------------------
    // SCC カートが無いとき: メモリマッパー (DOS2 のマッパー支援ルーチン) のセグメントを 8 つ借りて曲を読み込み、
    // FM・PSG だけ演奏する。SCC のレジスタ (ページ2) やカートのバンクレジスタには書かない。
    // ---------------------------------------------------------------------------
    static bool mapperOn; static int allocNext, allocLimit, freed, fdSeg = 2;
    static byte[] mapRam = new byte[0x40000];

    static int RamTest(string bigPath, string smallPath, string outDir)
    {
        int bad = 0;
        corruptEvery = 0;
        // 借りられないとき (セグメントが 5 つしかない): 借りた分を返して、演奏できないまま
        mapperOn = true; allocNext = 4; allocLimit = 5; freed = 0;
        Set("scc_ok", 0); Set("ram_mode", 0); Set("playing", 0); Set("st_mode", 0);
        Call("ram_setup");
        bool okf = cpu.Mem[S("ram_mode")] == 0 && cpu.Mem[S("scc_ok")] == 0 && freed == 5;
        Console.WriteLine(string.Format("RamTest: 足りないとき ram_mode={0} scc_ok={1} freed={2} {3}", cpu.Mem[S("ram_mode")], cpu.Mem[S("scc_ok")], freed, okf ? "ok" : "FAIL"));
        if (!okf) bad++;
        // 借りられるとき
        allocNext = 4; allocLimit = 100; freed = 0;
        Call("ram_setup");
        bool oks = cpu.Mem[S("ram_mode")] == 1 && cpu.Mem[S("scc_ok")] == 1 && cpu.Mem[S("map_segs")] == 4 && cpu.Mem[S("map_segs") + 7] == 11 && cpu.Mem[S("map_p1")] == 2;
        Console.WriteLine(string.Format("RamTest: セグメントを借りた ram_mode={0} segs={1}-{2} {3}", cpu.Mem[S("ram_mode")], cpu.Mem[S("map_segs")], cpu.Mem[S("map_segs") + 7], oks ? "ok" : "FAIL"));
        if (!oks) return 1;

        int illegal = 0;
        cpu.ReadHook = a => (a >= 0x4000 && a < 0x6000) ? mapRam[fdSeg * 0x4000 + (a - 0x4000)] : cpu.Mem[a];
        cpu.WriteHook = (a, v) =>
        {
            if (a >= 0x4000 && a < 0x6000) { mapRam[fdSeg * 0x4000 + (a - 0x4000)] = v; return; }
            if (a == 0x9000 || a == 0xBFFE || a == 0xBFFF || (a >= 0x9800 && a < 0x98A0) || (a >= 0x6000 && a < 0x8000)) { illegal++; return; }
            cpu.Mem[a] = v;
        };
        int[] psg = new int[16]; for (int i = 0; i < 16; i++) psg[i] = -1;
        int psgSel = 0;
        cpu.Out = (p, v) => { if (p == 0xA0) psgSel = v & 15; else if (p == 0xA1) psg[psgSel] = v; else if (p == 0xFD) fdSeg = v; else OutPort(p, v); };
        for (int i = 0x9800; i < 0x98A0; i++) cpu.Mem[i] = 0xFF;

        foreach (var song in new[] { new { Path = bigPath, Name = "AD0011.SCM", Stream = 1 }, new { Path = smallPath, Name = "AD0012.SCM", Stream = 0 } })
        {
            byte[] d = File.ReadAllBytes(song.Path);
            files[song.Name] = d;
            Array.Clear(mapRam, 0, mapRam.Length);
            if (!Request("AIRDECK " + (20 + song.Stream) + " PLAY " + song.Name)) return 1;
            if (cpu.Mem[S("playing")] != 1 || cpu.Mem[S("st_mode")] != song.Stream) { Console.WriteLine("RamTest: 演奏が始まらない " + song.Name); return 1; }
            if (fdSeg != 2) { Console.WriteLine("RamTest: 読み込みのあとページ1 のセグメントが戻っていない"); bad++; }
            int frames, loopFrame;
            SccConvert.MeasureScm(d, out frames, out loopFrame);
            var sim = SccConvert.Simulate(d, Math.Min(frames + 400, 8000));
            int mism = 0;
            for (int f = 0; f < sim.Count; f++)
            {
                Call("irq_handler");
                if (fdSeg != 2) { bad++; break; }
                if (song.Stream == 1) Call("stream_fill");
                int[] e = sim[f];
                for (int r = 0x90; r < 0xE0; r++)
                {
                    if (e[r] < 0 || r == 0x9E || r == 0x9F) continue;
                    if (RegGot(r, psg) != e[r]) { if (mism < 5) Console.WriteLine(string.Format("RamTest frame {0} reg {1:X2}: expected {2} got {3}", f, r, e[r], RegGot(r, psg))); mism++; }
                }
            }
            bool sccUntouched = true;
            for (int i = 0x9800; i < 0x98A0; i++) if (cpu.Mem[i] != 0xFF) sccUntouched = false;
            Console.WriteLine(string.Format("RamTest: {0} ({1}) {2} frames, FM/PSG mismatches={3}, SCC/バンクへの書き込み={4} {5}",
                song.Name, song.Stream == 1 ? "読み足し" : "一括", sim.Count, mism, illegal, mism == 0 && illegal == 0 && sccUntouched ? "ok" : "FAIL"));
            if (mism != 0 || illegal != 0 || !sccUntouched) bad++;
            // ループした回数: 曲の終わりを越えた分だけ数える (読み足しは 7600 フレームで 1 回、一括は計算どおり)
            int loopLen = frames - loopFrame;
            int wantLoops = sim.Count <= frames ? 0 : (sim.Count - frames - 1) / loopLen + 1;
            int gotLoops = cpu.Mem[S("loop_cnt")];
            bool okl = Math.Abs(gotLoops - wantLoops) <= (song.Stream == 1 ? 0 : 1) && gotLoops > 0;
            Console.WriteLine(string.Format("RamTest: {0} ループした回数 {1} (計算 {2}) {3}", song.Name, gotLoops, wantLoops, okl ? "ok" : "FAIL"));
            if (!okl) bad++;
            if (song.Stream == 1)
            {
                Call("time_update");
                Call("time_update");
                string row = VfdRow(5, 9, 8);
                bool okd = row == "1 LOOP  ";
                Set("loop_cnt", 12); Call("time_update");
                string row2 = VfdRow(5, 9, 8);
                okd &= row2 == "12 LOOPS";
                Console.WriteLine(string.Format("RamTest: 経過時間の横 \"{0}\" \"{1}\" {2}", row, row2, okd ? "ok" : "FAIL"));
                if (!okd) bad++;
                Render(Path.Combine(outDir, "preview-loops.png"));
                Set("loop_cnt", gotLoops);
            }
        }
        Set("fm_ok", 1);
        Call("draw_static");
        Render(Path.Combine(outDir, "preview-ramplay.png"));
        Call("halt_song");
        Call("ram_free");
        bool okr = freed == 8 && cpu.Mem[S("ram_mode")] == 0;
        Console.WriteLine(string.Format("RamTest: 終わるときにセグメントを返す freed={0} {1}", freed, okr ? "ok" : "FAIL"));
        if (!okr) bad++;
        mapperOn = false;
        return bad;
    }

    // 表示管の文字 (タイル番号 = ASCII) を名前テーブルから読む
    static string VfdRow(int row, int col, int n)
    {
        var sb = new StringBuilder();
        for (int i = 0; i < n; i++) { int t = vram[0x1800 + row * 32 + col + i]; sb.Append(t >= 32 && t < 128 ? (char)t : '?'); }
        return sb.ToString();
    }

    // ランチャー (AirDesk) の AIRDESK.REQ: QUIT で終わる、HOLD の間は読まない、ほかは BUSY、起動時に残っていた依頼は無視
    static int DeskTest()
    {
        int bad = 0;
        Func<string> sts = () => { byte[] b; return files.TryGetValue("AIRDESK.STS", out b) ? Encoding.ASCII.GetString(b) : null; };
        Action<string, bool, string, string> step = (req, quit, want, what) =>
        {
            if (req != null) files["AIRDESK.REQ"] = Encoding.ASCII.GetBytes(req + "\r\n");
            files.Remove("AIRDESK.STS");
            Call("desk_poll");
            bool q = cpu.Mem[S("desk_quit")] != 0;
            string s = sts();
            bool ok = q == quit && s == want;
            Console.WriteLine(string.Format("DeskTest: {0}: quit={1} sts={2} {3}", what, q, s == null ? "-" : s.Trim(), ok ? "ok" : "FAIL"));
            if (!ok) bad++;
        };
        Set("desk_boot", 1); Set("desk_hold", 0); Set("desk_quit", 0); Set("desk_last", 0);
        files.Remove("AIRDESK.REQ");
        step(null, false, null, "ファイルがなくても止まらない");
        step("AIRDESK 3 QUIT", true, "AIRDESK 3 OK\r\n", "起動時にファイルがなければ、次の QUIT は実行する");
        Set("desk_boot", 1); Set("desk_quit", 0);
        step("AIRDESK 5 QUIT", false, null, "起動時に残っていた QUIT は無視");
        step(null, false, null, "同じ番号は無視");
        step("AIRDESK 6 RUN AIRFRAME", false, "AIRDESK 6 BUSY\r\n", "RUN には BUSY");
        step("AIRDESK 7 HOLD 4", false, "AIRDESK 7 HOLD\r\n", "HOLD");
        files["AIRDESK.REQ"] = Encoding.ASCII.GetBytes("AIRDESK 8 QUIT\r\n");
        for (int i = 0; i < 3; i++) step(null, false, null, "HOLD の間は読まない " + (i + 1));
        step(null, true, "AIRDESK 8 OK\r\n", "HOLD のあとの QUIT で終わる");
        Set("desk_quit", 0);
        step("AIRDESK 12345678901 QUIT", false, "AIRDESK 12345678 BUSY\r\n", "長すぎる番号は BUSY");
        return bad;
    }

    static bool Request(string line)
    {
        byte[] b = Encoding.ASCII.GetBytes(line);
        int a = S("reqbuf");
        for (int i = 0; i < b.Length; i++) cpu.Mem[a + i] = b[i];
        cpu.Mem[a + b.Length] = 0;
        Set("reqlen", b.Length);
        Call("handle_req");
        return true;
    }

    static string FcbName(int fcb)
    {
        string n = Encoding.ASCII.GetString(cpu.Mem, fcb + 1, 8).Trim();
        string e = Encoding.ASCII.GetString(cpu.Mem, fcb + 9, 3).Trim();
        return e.Length > 0 ? n + "." + e : n;
    }

    static int flushes;
    static void Bdos()
    {
        int fcb = cpu.DE;
        if ((cpu.C == 0x0F || cpu.C == 0x16) && FcbName(fcb).StartsWith("AIRDESK.") && cpu.Mem[fcb] != 1)
            throw new Exception("AIRDESK.* は A: (ドライブ 1) で開く: " + FcbName(fcb) + " drive=" + cpu.Mem[fcb]);
        switch (cpu.C)
        {
            case 0x0F:
                {
                    byte[] f;
                    if (!files.TryGetValue(FcbName(fcb), out f)) { cpu.A = 0xFF; break; }
                    cpu.Mem[fcb + 0x10] = (byte)f.Length; cpu.Mem[fcb + 0x11] = (byte)(f.Length >> 8);
                    cpu.Mem[fcb + 0x12] = (byte)(f.Length >> 16); cpu.Mem[fcb + 0x13] = (byte)(f.Length >> 24);
                    cpu.A = 0; break;
                }
            case 0x10: cpu.A = 0; break;
            case 0x1A: dta = cpu.DE; break;
            case 0x6F: cpu.B = 2; cpu.A = 0; break;             // _DOSVER: DOS2 (Nextor) として、_FLUSH も通る
            case 0x5F: flushes++; cpu.A = 0; break;            // _FLUSH
            case 0x27:
                {
                    byte[] f = files[FcbName(fcb)];
                    int rs = cpu.Mem[fcb + 0x0E] | cpu.Mem[fcb + 0x0F] << 8;
                    long rr = cpu.Mem[fcb + 0x21] | cpu.Mem[fcb + 0x22] << 8 | cpu.Mem[fcb + 0x23] << 16 | (long)cpu.Mem[fcb + 0x24] << 24;
                    long pos = rr * rs;
                    int want = cpu.HL;
                    int n = (int)Math.Max(0, Math.Min((long)want * rs, f.Length - pos)) / rs;
                    for (int i = 0; i < n * rs; i++) cpu.Mem[(dta + i) & 0xFFFF] = f[pos + i];
                    bdosReads++;
                    if (corruptEvery > 0 && bdosReads % corruptEvery == 0 && n > 0) { cpu.Mem[dta + n * rs / 2] ^= 0x5A; corrupted++; }
                    rr += n;
                    cpu.Mem[fcb + 0x21] = (byte)rr; cpu.Mem[fcb + 0x22] = (byte)(rr >> 8); cpu.Mem[fcb + 0x23] = (byte)(rr >> 16); cpu.Mem[fcb + 0x24] = (byte)(rr >> 24);
                    cpu.HL = (ushort)n;
                    cpu.A = (byte)(n < want ? 1 : 0);
                    break;
                }
            case 0x16: files[FcbName(fcb)] = new byte[0]; cpu.A = 0; break;
            case 0x26:
                {
                    int rs = cpu.Mem[fcb + 0x0E] | cpu.Mem[fcb + 0x0F] << 8;
                    var w = new byte[cpu.HL * rs];
                    for (int i = 0; i < w.Length; i++) w[i] = cpu.Mem[(dta + i) & 0xFFFF];
                    var old = files[FcbName(fcb)];
                    files[FcbName(fcb)] = old.Concat(w).ToArray();
                    cpu.A = 0; break;
                }
            default: throw new Exception("unexpected BDOS function " + cpu.C.ToString("X2"));
        }
    }

    // play_frame を 1 フレームずつ動かし、SCC/PSG レジスタとメーター用の控えを
    // 変換ツールの Simulate (MSX 側と同じ解釈) の結果と比べる。8KB 以下の SCM で行う。
    static int PlayTest(string scmPath)
    {
        byte[] d = File.ReadAllBytes(scmPath);
        if (d.Length > 8192) { Console.WriteLine("PlayTest: SCM must be <= 8KB"); return 1; }
        Array.Clear(cpu.Mem, 0x4000, 0x2000);
        Array.Copy(d, 0, cpu.Mem, 0x4000, d.Length);
        for (int i = 0x9800; i < 0x98A0; i++) cpu.Mem[i] = 0xFF;
        int[] psg = new int[16]; for (int i = 0; i < 16; i++) psg[i] = -1;
        int psgSel = 0;
        cpu.Out = (p, v) => { if (p == 0xA0) psgSel = v & 15; else if (p == 0xA1) psg[psgSel] = v; else OutPort(p, v); };
        Set("ram_base", 0); Set("cur_block", 0); Set16("sptr", 0x4000 + SccConvert.HeaderSizeOf(d));
        Set16("loop_off", d[6] | d[7] << 8); Set("wait_cnt", 0); Set("playing", 1);
        int frames = 2000;
        var sim = SccConvert.Simulate(d, frames);
        int bad = 0;
        for (int f = 0; f < sim.Count; f++)
        {
            Call("play_frame");
            int[] e = sim[f];
            for (int r = 0; r < 0xE0; r++)
            {
                if (e[r] < 0 || r == 0x9E || r == 0x9F) continue;
                int got = RegGot(r, psg);
                if (got != e[r]) { if (bad < 5) Console.WriteLine(string.Format("frame {0} reg {1:X2}: expected {2} got {3}", f, r, e[r], got)); bad++; }
            }
            // メーター用の控え
            for (int c = 0; c < 5; c++) if (e[0x8A + c] >= 0 && cpu.Mem[S("sh_vol") + c] != e[0x8A + c]) { if (bad < 5) Console.WriteLine("sh_vol mismatch frame " + f); bad++; }
            if (e[0x8F] >= 0 && cpu.Mem[S("sh_en")] != e[0x8F]) { if (bad < 5) Console.WriteLine("sh_en mismatch frame " + f); bad++; }
            for (int c = 0; c < 3; c++) if (e[0x98 + c] >= 0 && cpu.Mem[S("sh_pvol") + c] != e[0x98 + c]) { if (bad < 5) Console.WriteLine("sh_pvol mismatch frame " + f); bad++; }
            if (e[0x97] >= 0 && cpu.Mem[S("sh_mix")] != e[0x97]) { if (bad < 5) Console.WriteLine("sh_mix mismatch frame " + f); bad++; }
            for (int c = 0; c < 9; c++) if (e[0xD0 + c] >= 0 && cpu.Mem[S("sh_fvol") + c] != e[0xD0 + c]) { if (bad < 5) Console.WriteLine("sh_fvol mismatch frame " + f); bad++; }
        }
        Console.WriteLine(string.Format("PlayTest: {0} frames, mismatches={1}, playing={2}", sim.Count, bad, cpu.Mem[S("playing")]));
        return bad == 0 ? 0 : 1;
    }

    static int S(string name)
    {
        int v;
        if (!sym.TryGetValue(name, out v)) throw new Exception("symbol not found: " + name);
        return v;
    }
    static void Set(string name, int v, int ofs = 0) { cpu.Mem[S(name) + ofs] = (byte)v; }
    static void Set16(string name, int v) { int a = S(name); cpu.Mem[a] = (byte)v; cpu.Mem[a + 1] = (byte)(v >> 8); }
    static void WriteStr(string name, string s, int size)
    {
        int a = S(name);
        for (int i = 0; i < size; i++) cpu.Mem[a + i] = (i < s.Length && i < size - 1) ? (byte)s[i] : (byte)0;
    }

    static void Call(string name)
    {
        cpu.Push(Sentinel);
        cpu.PC = (ushort)S(name);
        long n = 0;
        while (cpu.PC != Sentinel)
        {
            if (cpu.Halted) throw new Exception("HALT in " + name);
            cpu.Step();
            if (++n > 50000000) throw new Exception("too many steps in " + name + " PC=" + cpu.PC.ToString("X4"));
        }
    }

    static bool Bios(ushort pc)
    {
        if (pc >= 0x0100 && pc != 0xF37D && pc != 0xFFCA && !(pc >= 0xF200 && pc < 0xF230)) return false;
        switch (pc)
        {
            case 0xF37D: Bdos(); break;
            case 0x0024: case 0x0041: case 0x0044: case 0x0062: case 0x006C: case 0x006F: case 0x00CF: case 0x0156:
                break;
            case 0x0072:   // INIGRP
                for (int i = 0; i < 0x1800; i++) vram[i] = 0;
                for (int i = 0; i < 768; i++) vram[0x1800 + i] = (byte)i;
                for (int i = 0; i < 0x1800; i++) vram[0x2000 + i] = 0xF1;
                break;
            case 0x00A2: console.Append((char)cpu.A); break;
            case 0xF200:   // ALL_SEG (マッパー支援ルーチン)
                if (cpu.A != 0 || cpu.B != 0) throw new Exception("unexpected ALL_SEG");
                if (allocNext - 4 >= allocLimit) cpu.F |= 1;
                else { cpu.A = (byte)allocNext++; cpu.B = 0x8A; cpu.F &= 0xFE; }
                break;
            case 0xF203:   // FRE_SEG
                if (cpu.B != 0x8A) throw new Exception("unexpected FRE_SEG slot");
                freed++; cpu.F &= 0xFE; break;
            case 0xF221: cpu.A = 2; break;   // GET_P1
            case 0xFFCA:   // EXTBIO: マッパー支援ルーチンの表 (D=4 E=2)、UNAPI "TCP/IP" (ESERAMair の FW v1.4 から)
                if (cpu.DE == 0x0402) { if (mapperOn) { cpu.A = 32; cpu.B = 0x8A; cpu.C = 24; cpu.HL = 0xF200; } break; }
                if (cpu.DE != 0x2222 || Encoding.ASCII.GetString(cpu.Mem, 0xF847, 7) != "TCP/IP\0") throw new Exception("unexpected EXTBIO");
                if (cpu.A == 0) cpu.B = 1;
                else if (cpu.A == 1) { cpu.A = 1; cpu.B = 0xFF; cpu.HL = 0x4100; }
                break;
            case 0x001C:   // CALSLT: TCPIP_GET_IPINFO (自分の IP) -> 192.168.1.9
                if (cpu.IX != 0x4100 || cpu.IY >> 8 != 1 || cpu.A != 2 || cpu.B != 1) throw new Exception("unexpected CALSLT");
                cpu.A = 0; cpu.HL = 0xA8C0; cpu.DE = 0x0901;
                break;
            default: throw new Exception("unexpected BIOS call " + pc.ToString("X4"));
        }
        cpu.PC = cpu.Pop();
        return true;
    }

    static void OutPort(byte p, byte v)
    {
        switch (p)
        {
            case 0x98: vram[vaddr & 0x3FFF] = v; vaddr++; latch = -1; break;
            case 0x99:
                if (latch < 0) { latch = v; break; }
                if ((v & 0x80) != 0)
                {
                    int r = v & 0x3F; vreg[r] = (byte)latch;
                    if (r == 16) { palIdx = latch & 15; palByte = 0; }
                }
                else vaddr = (v & 0x3F) << 8 | latch;
                latch = -1;
                break;
            case 0x9A:
                if (palByte == 0) { pal[palIdx] = (pal[palIdx] & 0x0F0) | ((v >> 4) & 7) << 8 | (v & 7); palByte = 1; }
                else { pal[palIdx] = (pal[palIdx] & 0x707) | (v & 7) << 4; palByte = 0; palIdx = (palIdx + 1) & 15; }
                break;
            case 0xA8: ppiA8 = v; break;
            case 0x7C: fmSel = v & 0x3F; break;
            case 0x7D: fm[fmSel] = v; break;
        }
    }

    static Color PalColor(int i)
    {
        int c = pal[i & 15];
        return Color.FromArgb(((c >> 8) & 7) * 255 / 7, ((c >> 4) & 7) * 255 / 7, (c & 7) * 255 / 7);
    }

    static void Render(string file)
    {
        const int scale = 3, border = 8;
        using (var bmp = new Bitmap((256 + border * 2) * scale, (192 + border * 2) * scale))
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(PalColor(1));
            for (int y = 0; y < 192; y++)
                for (int x = 0; x < 256; x++)
                {
                    int row = y >> 3, col = x >> 3, bank = row >> 3;
                    int name = vram[0x1800 + row * 32 + col];
                    int pat = vram[bank * 0x800 + name * 8 + (y & 7)];
                    int clr = vram[0x2000 + bank * 0x800 + name * 8 + (y & 7)];
                    int c = ((pat << (x & 7)) & 0x80) != 0 ? clr >> 4 : clr & 15;
                    if (c == 0) c = 1;
                    using (var b = new SolidBrush(PalColor(c)))
                        g.FillRectangle(b, (x + border) * scale, (y + border) * scale, scale, scale);
                }
            bmp.Save(file, ImageFormat.Png);
        }
        Console.WriteLine("wrote " + file);
    }

    // BIOS フォントの代わりに Windows のフォントから 8x8 の文字を作る
    static void MakeFont(int addr)
    {
        using (var bmp = new Bitmap(8, 8))
        using (var g = Graphics.FromImage(bmp))
        using (var font = new Font("Consolas", 8f, FontStyle.Regular, GraphicsUnit.Pixel))
        {
            g.TextRenderingHint = TextRenderingHint.SingleBitPerPixelGridFit;
            for (int ch = 32; ch < 128; ch++)
            {
                g.Clear(Color.Black);
                g.DrawString(((char)ch).ToString(), font, Brushes.White, -1, -1);
                for (int y = 0; y < 8; y++)
                {
                    int b = 0;
                    for (int x = 0; x < 8; x++) if (bmp.GetPixel(x, y).R > 128) b |= 0x80 >> x;
                    cpu.Mem[addr + ch * 8 + y] = (byte)b;
                }
            }
        }
    }
}
