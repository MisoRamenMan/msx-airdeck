// ESERAMair REST API クライアント (airdeck.ps1 と同じ手順・ファイル名規則)
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

public class EseramResponse
{
    public int Status;
    public byte[] Bytes;
    public string Text { get { return Encoding.UTF8.GetString(Bytes); } }
    public bool Ok { get { return Status >= 200 && Status < 300; } }
}

public class EseramClient
{
    public string BaseUrl;
    public int TimeoutMs = 20000;

    static EseramClient()
    {
        ServicePointManager.Expect100Continue = false;   // Pico の簡易サーバー向け
    }

    // "192.168.1.50" / "192.168.1.50:8080" / "http://eseram.local:8080/" のどれでも可
    public EseramClient(string host)
    {
        string h = (host ?? "").Trim();
        if (h.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) h = h.Substring(7);
        h = h.TrimEnd('/');
        if (h.Length == 0) throw new Exception("ESERAMair のアドレスを入力してください");
        if (h.IndexOf(':') < 0) h += ":8080";
        BaseUrl = "http://" + h;
    }

    public const string DefaultHost = "eseram.local";

    // つながるアドレス: まず指定のアドレス、IP アドレスで指定していてだめなら (DHCP で IP が変わった)
    //  名前 (eseram.local)。どちらも答えなければ null。確かめは状態の問い合わせ (GET /fat/status、短い時間切れ) で
    //  する (ESERAMair の Pico は同時に 1 つしか受け付けないので、中身のない TCP 接続は使わない)
    public static string PickHost(string host)
    {
        var u = new Uri(new EseramClient(host).BaseUrl);
        if (Answers(host, 2500)) return host;
        IPAddress ip;
        if (!IPAddress.TryParse(u.Host, out ip)) return null;
        return Answers(DefaultHost, 5000) ? DefaultHost : null;
    }

    static bool Answers(string host, int timeoutMs)
    {
        try { return new EseramClient(host) { TimeoutMs = timeoutMs }.Request("GET", "/fat/status", null).Ok; }
        catch (Exception) { return false; }
    }

    public EseramResponse Request(string method, string path, byte[] body)
    {
        var req = (HttpWebRequest)WebRequest.Create(BaseUrl + path);
        req.Method = method;
        req.Timeout = TimeoutMs;
        req.ReadWriteTimeout = TimeoutMs;
        req.KeepAlive = false;          // 同時に 1 リクエストしか受け付けないため
        if (body != null)
        {
            req.ContentType = "application/octet-stream";
            req.ContentLength = body.Length;
            using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
        }
        else if (method != "GET")
        {
            req.ContentLength = 0;
        }
        HttpWebResponse res;
        try { res = (HttpWebResponse)req.GetResponse(); }
        catch (WebException ex)
        {
            res = ex.Response as HttpWebResponse;
            if (res == null)
                throw new Exception(BaseUrl + " が応答しません (" + ex.Message + ")。"
                    + "続くときは ESERAMair の Pico が止まっている可能性があるので、MSX の電源を入れ直してください"
                    + " (MSX のリセットでは Pico は再起動しません)。");
        }
        using (res)
        using (var ms = new MemoryStream())
        {
            res.GetResponseStream().CopyTo(ms);
            return new EseramResponse { Status = (int)res.StatusCode, Bytes = ms.ToArray() };
        }
    }

    static void Check(EseramResponse r, string what)
    {
        if (!r.Ok) throw new Exception(string.Format("{0} に失敗しました (HTTP {1}): {2}", what, r.Status, r.Text));
    }

    public void PutFile(string name, byte[] data)
    {
        Check(Request("POST", "/fat/files/" + name, data), name + " の書き込み");
    }

    public bool FileExists(string name)
    {
        return Request("GET", "/fat/files/" + name + "?stat=true", null).Status == 200;
    }

    public List<string> ListFiles()
    {
        var r = Request("GET", "/fat/files", null);
        Check(r, "ファイル一覧の取得");
        var list = new List<string>();
        var arr = new JavaScriptSerializer().DeserializeObject(r.Text) as object[];
        if (arr != null)
            foreach (var o in arr)
            {
                var d = o as Dictionary<string, object>;
                if (d != null && d.ContainsKey("name") && (!d.ContainsKey("type") || (string)d["type"] == "file"))
                    list.Add((string)d["name"]);
            }
        return list;
    }

    public string Status()
    {
        var r = Request("GET", "/fat/status", null);
        Check(r, "状態の取得");
        return r.Text;
    }

    // ---- 再生依頼 (AIRDECK.REQ) ----
    public class RequestInfo { public int Seq; public string File; public string Text; }

    public RequestInfo GetRequest()
    {
        var info = new RequestInfo();
        var r = Request("GET", "/fat/files/AIRDECK.REQ", null);
        if (r.Status == 200)
        {
            info.Text = Encoding.ASCII.GetString(r.Bytes).Trim();
            var m = Regex.Match(info.Text, @"^AIRDECK (\d+)");
            if (m.Success) info.Seq = int.Parse(m.Groups[1].Value);
            m = Regex.Match(info.Text, @"^AIRDECK \d+ PLAY (\S+)");
            if (m.Success) info.File = m.Groups[1].Value;
        }
        return info;
    }

    void PutRequest(string line)
    {
        PutFile("AIRDECK.REQ", Encoding.ASCII.GetBytes(line + "\r\n"));
    }

    public const int StreamThreshold = 0x10000;     // これ以上の曲は MSX が読み足しながら再生する
    public int StopWaitMs = 3500;                   // 停止を依頼してから MSX が読み込みをやめるまで待つ時間

    public string Play(byte[] scm) { return Play(scm, null); }

    // MSX のディスク読み込みと PC からの書き込みが重なると ESERAMair の Pico が止まることがあるので、
    //  1. 前の曲が 64KB 超 (MSX が読み足し再生中かもしれない) なら、先に停止を依頼して待つ
    //  2. 古い曲ファイル (直前の分は残す) を消す
    //  3. 新しい曲を置く
    //  4. 最後に AIRDECK.REQ を書き換える (MSX はこれを見てから曲を読む)
    public string Play(byte[] scm, Action<string> progress)
    {
        var prev = GetRequest();
        int seq = prev.Seq;
        bool keepPrev = prev.File != null;
        if (prev.File != null && FileSize(prev.File) >= StreamThreshold)
        {
            if (progress != null) progress("読み足し再生中の曲を止めてから送ります (約 " + (StopWaitMs / 1000.0).ToString("0.#") + " 秒)");
            seq = (seq % 9999) + 1;
            PutRequest(string.Format("AIRDECK {0} STOP", seq));
            System.Threading.Thread.Sleep(StopWaitMs);
            keepPrev = false;           // 止めたので、もう MSX は読まない
        }
        seq = (seq % 9999) + 1;
        string name = string.Format("AD{0:D4}.SCM", seq);
        DeleteOldSongs(keepPrev ? prev.File : null);
        // 空きが足りなければ直前の (短い) 曲も消す。それでも足りなければ書き込まない
        // (容量不足で書き込みに失敗すると ESERAMair が不安定になることがあったため)
        if (FreeSpace() < scm.Length + FreeMargin && keepPrev)
        {
            DeleteOldSongs(null);
        }
        long free = FreeSpace();
        if (free < scm.Length + FreeMargin)
            throw new Exception(string.Format("ESERAMair の空き容量が足りません (空き {0}KB / 必要 {1}KB)。不要なファイルを消してください",
                free / 1024, (scm.Length + FreeMargin) / 1024));
        PutFile(name, scm);
        PutRequest(string.Format("AIRDECK {0} PLAY {1}", seq, name));
        return name;
    }

    const int FreeMargin = 16 * 1024;   // クラスタの端数などの余裕

    // AD0000.SCM 形式の曲ファイルを消す (keep は残す)。前の名前の S0000.SCM と PLAY.REQ も片付ける
    void DeleteOldSongs(string keep)
    {
        foreach (var f in ListFiles())
        {
            if ((Regex.IsMatch(f, @"^(AD|S)\d{4}\.SCM$", RegexOptions.IgnoreCase)
                    && !string.Equals(f, keep, StringComparison.OrdinalIgnoreCase))
                || string.Equals(f, "PLAY.REQ", StringComparison.OrdinalIgnoreCase))
                Request("DELETE", "/fat/files/" + f, null);
        }
    }

    // 前の名前 (SCC Player for ESERAMair) のファイルを片付ける: SCCPLAY.BIN / PLAY.REQ / S0000.SCM
    void DeleteLegacyFiles()
    {
        foreach (var f in ListFiles())
        {
            if (string.Equals(f, "SCCPLAY.BIN", StringComparison.OrdinalIgnoreCase)
                || string.Equals(f, "PLAY.REQ", StringComparison.OrdinalIgnoreCase)
                || Regex.IsMatch(f, @"^S\d{4}\.SCM$", RegexOptions.IgnoreCase))
                Request("DELETE", "/fat/files/" + f, null);
        }
    }

    // RAM ディスクの空き (バイト)
    public long FreeSpace()
    {
        var d = new JavaScriptSerializer().DeserializeObject(Status()) as Dictionary<string, object>;
        if (d == null || !d.ContainsKey("free_size")) throw new Exception("ESERAMair の空き容量がわかりません: " + Status());
        return Convert.ToInt64(d["free_size"]);
    }

    // ファイルのサイズ (なければ 0)
    public long FileSize(string name)
    {
        var r = Request("GET", "/fat/files/" + name + "?stat=true", null);
        if (r.Status != 200) return 0;
        var d = new JavaScriptSerializer().DeserializeObject(r.Text) as Dictionary<string, object>;
        return (d != null && d.ContainsKey("size")) ? Convert.ToInt64(d["size"]) : 0;
    }

    public void Stop()
    {
        var prev = GetRequest();
        PutRequest(string.Format("AIRDECK {0} STOP", (prev.Seq % 9999) + 1));
    }

    // このアプリ (前の名前 SCCPLAY.BIN の版も含む) が書いた AUTOEXEC.BAS か
    static bool IsOurAutoexec(byte[] b)
    {
        string s = Encoding.ASCII.GetString(b);
        return s.IndexOf("AIRDECK.BIN", StringComparison.OrdinalIgnoreCase) >= 0
            || s.IndexOf("SCCPLAY.BIN", StringComparison.OrdinalIgnoreCase) >= 0;
    }

    // ESERAMair の AUTOEXEC.BAS: "shelf" = AirDesk のランチャーがある / "none" = なし
    //  / "ours" = このアプリが書いたもの / "other" = 利用者のもの
    public string AutoexecState()
    {
        if (FileExists(ShelfCatalog)) return "shelf";
        var r = Request("GET", "/fat/files/AUTOEXEC.BAS", null);
        if (r.Status != 200) return "none";
        return IsOurAutoexec(r.Bytes) ? "ours" : "other";
    }

    // MSX 側プレイヤーと自動起動の AUTOEXEC.BAS を書き込む。slot: 2, 0x82 (=2-0), 0xFF (=自動)
    // 利用者が作った AUTOEXEC.BAS があれば AUTOEXEC.BAK として残す (BAK が既にあれば上書きしない)。
    // AirDesk のランチャーがあるときは AUTOEXEC.BAS に触らず、ランチャーに登録する。
    // 戻り値: ランチャーに登録したら "SHELF"、AUTOEXEC.BAS を残したら "AUTOEXEC.BAK"、それ以外は null
    public string Setup(byte[] playerBin, int slot)
    {
        if (FileExists(ShelfCatalog))
        {
            SetupShelf(playerBin, slot);
            DeleteLegacyFiles();
            return "SHELF";
        }
        string backup = null;
        var cur = Request("GET", "/fat/files/AUTOEXEC.BAS", null);
        if (cur.Status == 200 && !IsOurAutoexec(cur.Bytes)
            && !FileExists("AUTOEXEC.BAK"))
        {
            PutFile("AUTOEXEC.BAK", cur.Bytes);
            backup = "AUTOEXEC.BAK";
        }
        SetupFiles(playerBin, slot);
        DeleteLegacyFiles();
        return backup;
    }

    static string SlotText(int slot) { return slot == 0xFF ? "&HFF" : string.Format("&H{0:X2}", slot); }

    // ---- AirDesk のランチャー ----
    //  AIRDESK.CAT: 1 行目 AIRDESK1 / 2 行目 自動起動する ID / 3 行目 待ち秒数 / 4 行目から "ID,タイトル"
    //  (MSX の文字コード = 半角カナは Shift_JIS の 1 バイト文字と同じ)
    public const string ShelfCatalog = "AIRDESK.CAT";
    const string ShelfId = "AIRDECK";
    const string ShelfTitle = "AirDeck  SCC ﾌﾟﾚｲﾔｰ";

    void SetupShelf(byte[] playerBin, int slot)
    {
        var sjis = Encoding.GetEncoding(932);
        var cat = Request("GET", "/fat/files/" + ShelfCatalog, null);
        Check(cat, ShelfCatalog + " の読み込み");
        var lines = new List<string>(sjis.GetString(cat.Bytes).TrimEnd('\x1A').Replace("\r\n", "\n").Split('\n'));
        while (lines.Count > 0 && lines[lines.Count - 1].Length == 0) lines.RemoveAt(lines.Count - 1);
        if (lines.Count < 3 || lines[0] != "AIRDESK1") throw new Exception(ShelfCatalog + " の形式が違います");
        // すでにランチャーにあればタイトルは利用者のものを残す
        bool found = false;
        for (int i = 3; i < lines.Count; i++)
            if (lines[i].StartsWith(ShelfId + ",", StringComparison.Ordinal)) found = true;
        if (!found) lines.Add(ShelfId + "," + ShelfTitle);

        // 起動用の BASIC: プレイヤーを起動し、ESC で BASIC に戻ったらランチャーに戻る
        string app = "10 CLEAR 200,&HA000:BLOAD\"AIRDECK.BIN\":POKE &HC003," + SlotText(slot)
                   + ":DEFUSR=&HC000:A=USR(0)\r\n20 ON ERROR GOTO 30:OPEN \"AIRDESK.MEM\" FOR INPUT AS #1:INPUT #1,H!:CLOSE #1:CLEAR 200,H!:RUN \"AIRDESK.BAS\"\r\n30 RUN \"AIRDESK.BAS\"\r\n";
        var b = new List<byte>(Encoding.ASCII.GetBytes(app));
        b.Add(0x1A);
        PutFile("AIRDECK.BIN", playerBin);
        PutFile(ShelfId + ".APP", b.ToArray());
        if (!found) PutFile(ShelfCatalog, sjis.GetBytes(string.Join("\r\n", lines) + "\r\n"));
    }

    void SetupFiles(byte[] playerBin, int slot)
    {
        string bas = "10 CLEAR 200,&HA000\r\n20 BLOAD \"AIRDECK.BIN\"\r\n30 POKE &HC003," + SlotText(slot)
                   + "\r\n40 DEFUSR=&HC000:A=USR(0)\r\n";
        var b = new List<byte>(Encoding.ASCII.GetBytes(bas));
        b.Add(0x1A);
        PutFile("AIRDECK.BIN", playerBin);
        PutFile("AUTOEXEC.BAS", b.ToArray());
    }
}
