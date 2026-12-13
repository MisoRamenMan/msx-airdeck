// MSX AirDeck - Windows 用の音楽プレーヤーアプリ
//  ライブラリ (追加した曲) をアルバム (ゲーム名ごと) とプレイリストで整理し、MSX に送って再生する
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

[assembly: AssemblyTitle("MSX AirDeck")]
[assembly: AssemblyProduct("MSX AirDeck")]
[assembly: AssemblyDescription("MSX 実機の SCC / FM 音源で VGM を再生する (ESERAMair 経由)")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

public class SongEntry
{
    public string Path;
    public string Title;            // 表示用 "ゲーム名 - 曲名"
    public string Track = "";       // 曲名
    public string Game = "";        // ゲーム名
    public int Frames;
    public int LoopFrame = -1;
    public byte[] Data;
    public string Chips = "";
    public string Error;
    public List<string> Warnings = new List<string>();

    // アルバム名: ゲーム名、なければフォルダ名
    public string Album
    {
        get
        {
            if (Game.Length > 0) return Game;
            string dir = System.IO.Path.GetDirectoryName(Path) ?? "";
            string name = System.IO.Path.GetFileName(dir);
            return name.Length > 0 ? name : "(不明)";
        }
    }

    public static SongEntry Load(string path)
    {
        string fname = System.IO.Path.GetFileNameWithoutExtension(path);
        var e = new SongEntry { Path = path, Title = fname, Track = fname };
        try
        {
            if (System.IO.Path.GetExtension(path).Equals(".scm", StringComparison.OrdinalIgnoreCase))
            {
                e.Data = File.ReadAllBytes(path);
                SccConvert.MeasureScm(e.Data, out e.Frames, out e.LoopFrame);
                string track, game;
                SccConvert.ScmParts(e.Data, out track, out game);
                if (track.Length > 0) e.Track = track;
                e.Game = game;
                e.Chips = ChipText((e.Data[8] & 2) != 0, (e.Data[8] & 4) != 0, (e.Data[8] & 1) != 0);
            }
            else
            {
                var vgm = SccConvert.LoadVgmFile(path);
                var s = SccConvert.FromVgm(vgm, fname, 60);
                e.Data = s.Data;
                e.Frames = s.Frames;
                e.LoopFrame = s.LoopFrame;
                if (s.Title.Length > 0) e.Track = s.Title;
                e.Game = s.Game;
                e.Chips = ChipText(s.UsesScc, s.UsesFm, s.UsesPsg);
                e.Warnings = s.Warnings;
            }
            e.Title = e.Game.Length > 0 ? e.Game + " - " + e.Track : e.Track;
        }
        catch (Exception ex)
        {
            e.Error = ex.Message;
        }
        return e;
    }

    static string ChipText(bool scc, bool fm, bool psg)
    {
        var l = new List<string>();
        if (scc) l.Add("SCC");
        if (fm) l.Add("FM");
        if (psg) l.Add("PSG");
        return string.Join("+", l);
    }

    // 連続再生で次の曲へ進むまでの秒数 (ループ曲はイントロ + ループ部 x loops)
    public double PlaySeconds(int loops)
    {
        if (LoopFrame < 0) return Frames / 60.0;
        return (LoopFrame + (double)(Frames - LoopFrame) * loops) / 60.0;
    }
}

public class Playlist
{
    public string Name;
    public List<SongEntry> Songs = new List<SongEntry>();
}

// 再生の進み具合を描く細いバー (表示管風の色)
public class ProgressStrip : Control
{
    double value;
    public double Value { get { return value; } set { this.value = Math.Max(0, Math.Min(1, value)); Invalidate(); } }
    public ProgressStrip()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        Height = 8;
    }
    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.Clear(Color.FromArgb(28, 32, 60));
        int w = (int)(Width * value);
        if (w > 0) using (var b = new SolidBrush(Color.FromArgb(70, 200, 230))) e.Graphics.FillRectangle(b, 0, 0, w, Height);
    }
}

public class MainForm : Form
{
    public const string AppVersion = "1.3.1";

    // 画面
    TextBox hostBox, searchBox, logBox;
    Label connLabel, npGame, npTitle, npTime, npNext, viewLabel;
    ProgressStrip npBar;
    TreeView tree;
    ListView list;
    CheckBox autoNext;
    NumericUpDown loopCount;
    Button upBtn, downBtn;
    Timer timer;
    ContextMenuStrip listMenu, treeMenu;

    // データ
    readonly List<SongEntry> library = new List<SongEntry>();
    readonly Dictionary<string, SongEntry> byPath = new Dictionary<string, SongEntry>(StringComparer.OrdinalIgnoreCase);
    readonly List<Playlist> playlists = new List<Playlist>();
    object view;                    // "all" / "album:<名前>" / Playlist
    List<SongEntry> viewSongs = new List<SongEntry>();

    // 再生
    SongEntry playing;
    List<SongEntry> queue = new List<SongEntry>();
    DateTime playStart;
    double playLength;
    bool busy, loaded;
    int setupSlot = 2;

    // 保存場所 (起動時の引数 --data <フォルダ> で変えられる。動作確認用)
    public static string SettingsDir = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AirDeck");

    // 前の名前 (SCC Player for ESERAMair) の保存先 %APPDATA%\SccPlayer があれば、中身を引き継ぐ
    public static void MigrateOldSettings()
    {
        try
        {
            string old = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SccPlayer");
            if (Directory.Exists(SettingsDir) || !Directory.Exists(old)) return;
            foreach (var f in Directory.GetFiles(old, "*", SearchOption.AllDirectories))
            {
                string dst = Path.Combine(SettingsDir, f.Substring(old.Length).TrimStart('\\'));
                Directory.CreateDirectory(Path.GetDirectoryName(dst));
                File.Copy(f, dst);
            }
        }
        catch { }
    }
    static string SettingsFile { get { return Path.Combine(SettingsDir, "settings.txt"); } }
    static string LibraryFile { get { return Path.Combine(SettingsDir, "library.txt"); } }
    static string PlaylistDir { get { return Path.Combine(SettingsDir, "playlists"); } }
    static string OldPlaylistFile { get { return Path.Combine(SettingsDir, "playlist.m3u"); } }

    static readonly Color VfdBack = Color.FromArgb(10, 12, 32);
    static readonly Color VfdText = Color.FromArgb(90, 210, 240);
    static readonly Color Amber = Color.FromArgb(255, 150, 40);

    public MainForm()
    {
        Text = "MSX AirDeck v" + AppVersion;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
        Font = new Font("Meiryo UI", 9F);
        ClientSize = new Size(1000, 680);
        MinimumSize = new Size(760, 480);
        AllowDrop = true;
        KeyPreview = true;

        // ---- 曲の一覧 ----
        list = new ListView
        {
            Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true,
            HideSelection = false, MultiSelect = true, AllowDrop = true
        };
        list.Columns.Add("", 26);
        list.Columns.Add("曲名", 360);
        list.Columns.Add("長さ", 56, HorizontalAlignment.Right);
        list.Columns.Add("ループ", 60, HorizontalAlignment.Right);
        list.Columns.Add("音源", 86);
        list.Columns.Add("サイズ", 68, HorizontalAlignment.Right);
        list.Columns.Add("ファイル", 170);
        list.DoubleClick += delegate { PlaySelected(); };

        // 一覧の上: 表示中の名前・検索・追加・並べ替え
        var listTools = NewRow();
        viewLabel = new Label { AutoSize = true, Font = new Font(Font.FontFamily, 10F, FontStyle.Bold), Margin = new Padding(4, 6, 12, 0) };
        listTools.Controls.Add(viewLabel);
        listTools.Controls.Add(new Label { Text = "検索:", AutoSize = true, Margin = new Padding(4, 7, 0, 0) });
        searchBox = new TextBox { Width = 160, Margin = new Padding(2, 4, 8, 0) };
        searchBox.TextChanged += delegate { ShowView(); };
        listTools.Controls.Add(searchBox);
        AddButton(listTools, "曲を追加…", delegate { AddFilesDialog(); });
        AddButton(listTools, "フォルダを追加…", delegate { AddFolderDialog(); });
        upBtn = AddButton(listTools, "▲", delegate { MoveSelected(-1); }); upBtn.Width = 32;
        downBtn = AddButton(listTools, "▼", delegate { MoveSelected(1); }); downBtn.Width = 32;

        var right = new Panel { Dock = DockStyle.Fill };
        right.Controls.Add(list);
        right.Controls.Add(listTools);

        // ---- 左: ライブラリのツリー ----
        tree = new TreeView { Dock = DockStyle.Fill, HideSelection = false, FullRowSelect = true, ShowLines = false, ItemHeight = 22 };
        tree.AfterSelect += delegate { OnTreeSelect(); };
        tree.NodeMouseClick += (s, e) => { if (e.Button == MouseButtons.Right) tree.SelectedNode = e.Node; };
        var treeTools = NewRow();
        AddButton(treeTools, "＋ プレイリスト", delegate { NewPlaylist(null); });

        var left = new Panel { Dock = DockStyle.Fill };
        left.Controls.Add(tree);
        left.Controls.Add(treeTools);

        var split = new SplitContainer { Dock = DockStyle.Fill, FixedPanel = FixedPanel.Panel1 };
        Load += delegate { split.SplitterDistance = 260; };   // 画面の大きさが決まってから
        split.Panel1.Controls.Add(left);
        split.Panel2.Controls.Add(right);

        // ---- ログ ----
        logBox = new TextBox
        {
            Dock = DockStyle.Bottom, Height = 80, Multiline = true, ReadOnly = true,
            ScrollBars = ScrollBars.Vertical, BackColor = SystemColors.Window
        };

        // ---- 再生操作 ----
        var transport = NewRow();
        AddButton(transport, "|◀ 前", delegate { PlayRelative(-1); });
        AddButton(transport, "▶ 再生", delegate { PlaySelected(); });
        AddButton(transport, "■ 停止", delegate { StopPlayback(); });
        AddButton(transport, "次 ▶|", delegate { PlayRelative(1); });
        autoNext = new CheckBox { Text = "連続再生", AutoSize = true, Margin = new Padding(16, 7, 0, 0) };
        transport.Controls.Add(autoNext);
        transport.Controls.Add(new Label { Text = "ループ", AutoSize = true, Margin = new Padding(8, 7, 0, 0) });
        loopCount = new NumericUpDown { Minimum = 1, Maximum = 9, Value = 2, Width = 40, Margin = new Padding(2, 4, 0, 0) };
        transport.Controls.Add(loopCount);
        transport.Controls.Add(new Label { Text = "回", AutoSize = true, Margin = new Padding(2, 7, 0, 0) });

        // ---- 再生中の表示 (表示管風) ----
        var np = new Panel { Dock = DockStyle.Top, Height = 96, BackColor = VfdBack, Padding = new Padding(14, 8, 14, 8) };
        npGame = new Label { AutoSize = true, ForeColor = Color.FromArgb(150, 160, 180), Location = new Point(14, 8), Text = "" };
        npTitle = new Label
        {
            AutoSize = false, ForeColor = VfdText, Location = new Point(12, 26), Height = 32,
            Font = new Font(Font.FontFamily, 16F, FontStyle.Bold), Text = "停止中", AutoEllipsis = true,
            Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right
        };
        npTime = new Label
        {
            AutoSize = false, ForeColor = Amber, TextAlign = ContentAlignment.MiddleRight,
            Font = new Font("Consolas", 14F, FontStyle.Bold), Size = new Size(170, 28),
            Anchor = AnchorStyles.Top | AnchorStyles.Right, Text = ""
        };
        npBar = new ProgressStrip { Location = new Point(14, 64), Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right };
        npNext = new Label { AutoSize = true, ForeColor = Color.FromArgb(150, 160, 180), Location = new Point(14, 76), Text = "" };
        np.Controls.AddRange(new Control[] { npGame, npTitle, npTime, npBar, npNext });
        np.Resize += delegate
        {
            npTime.Location = new Point(np.ClientSize.Width - npTime.Width - 14, 28);
            npTitle.Width = npTime.Left - npTitle.Left - 8;
            npBar.Width = np.ClientSize.Width - 28;
        };

        // ---- 接続 ----
        var top = NewRow();
        top.Controls.Add(new Label { Text = "ESERAMair:", AutoSize = true, Margin = new Padding(4, 7, 0, 0) });
        // 初期値は ESERAMair の名前 (mDNS)。DHCP で IP が変わっても入れ直さずに済む。IP も入れられる
        hostBox = new TextBox { Width = 170, Margin = new Padding(4, 4, 0, 0), Text = "eseram.local" };
        top.Controls.Add(hostBox);
        AddButton(top, "接続確認", delegate { CheckConnection(); });
        AddButton(top, "MSX側を準備…", delegate { SetupMsx(); });
        connLabel = new Label { Text = "", AutoSize = true, Margin = new Padding(8, 7, 0, 0) };
        top.Controls.Add(connLabel);

        // Dock は後から追加したものが外側になる
        Controls.Add(split);
        Controls.Add(logBox);
        Controls.Add(transport);
        Controls.Add(np);
        Controls.Add(top);

        BuildMenus();
        DragEnter += OnDragEnter; DragDrop += OnDragDrop;
        list.DragEnter += OnDragEnter; list.DragDrop += OnDragDrop;
        KeyDown += OnKeyDown;

        timer = new Timer { Interval = 250 };
        timer.Tick += delegate { OnTick(); };
        timer.Start();

        LoadSettings();
        FormClosing += delegate { if (loaded) SaveAll(); };
        Shown += delegate { LoadLibraryAsync(); };
    }

    static FlowLayoutPanel NewRow()
    {
        return new FlowLayoutPanel
        {
            Dock = DockStyle.Top, AutoSize = true, WrapContents = false,
            Padding = new Padding(4, 4, 4, 2)
        };
    }

    static Button AddButton(FlowLayoutPanel row, string text, EventHandler onClick)
    {
        var b = new Button { Text = text, AutoSize = true, Margin = new Padding(2), MinimumSize = new Size(0, 26) };
        b.Click += onClick;
        row.Controls.Add(b);
        return b;
    }

    void Log(string msg)
    {
        if (InvokeRequired) { BeginInvoke(new Action<string>(Log), msg); return; }
        logBox.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + msg + Environment.NewLine);
    }

    static string Time(double sec)
    {
        int s = (int)Math.Round(sec);
        return string.Format("{0}:{1:D2}", s / 60, s % 60);
    }

    // ------------------------------------------------------------------ メニュー
    void BuildMenus()
    {
        listMenu = new ContextMenuStrip();
        listMenu.Opening += (s, e) =>
        {
            listMenu.Items.Clear();
            bool any = list.SelectedItems.Count > 0;
            listMenu.Items.Add("再生", null, delegate { PlaySelected(); }).Enabled = any;
            var add = new ToolStripMenuItem("プレイリストに追加") { Enabled = any };
            foreach (var pl in playlists)
            {
                var target = pl;
                add.DropDownItems.Add(pl.Name, null, delegate { AddToPlaylist(target, SelectedSongs()); });
            }
            if (playlists.Count > 0) add.DropDownItems.Add(new ToolStripSeparator());
            add.DropDownItems.Add("新しいプレイリスト…", null, delegate { NewPlaylist(SelectedSongs()); });
            listMenu.Items.Add(add);
            if (view is Playlist)
                listMenu.Items.Add("このプレイリストから外す", null, delegate { RemoveFromPlaylist(); }).Enabled = any;
            listMenu.Items.Add("ライブラリから削除…", null, delegate { RemoveFromLibrary(); }).Enabled = any;
            listMenu.Items.Add(new ToolStripSeparator());
            listMenu.Items.Add("エクスプローラーで表示", null, delegate
            {
                var s1 = SelectedSongs().FirstOrDefault();
                if (s1 != null && File.Exists(s1.Path)) System.Diagnostics.Process.Start("explorer.exe", "/select,\"" + s1.Path + "\"");
            }).Enabled = any;
        };
        list.ContextMenuStrip = listMenu;

        treeMenu = new ContextMenuStrip();
        treeMenu.Opening += (s, e) =>
        {
            treeMenu.Items.Clear();
            var node = tree.SelectedNode;
            var pl = node != null ? node.Tag as Playlist : null;
            treeMenu.Items.Add("新しいプレイリスト…", null, delegate { NewPlaylist(null); });
            if (pl != null)
            {
                treeMenu.Items.Add("名前を変更…", null, delegate { RenamePlaylist(pl); });
                treeMenu.Items.Add("削除…", null, delegate { DeletePlaylist(pl); });
            }
            string album = node != null ? node.Tag as string : null;
            if (album != null && album.StartsWith("album:"))
                treeMenu.Items.Add("このアルバムをプレイリストに…", null, delegate { NewPlaylist(AlbumSongs(album.Substring(6)), album.Substring(6)); });
        };
        tree.ContextMenuStrip = treeMenu;
    }

    // ------------------------------------------------------------------ ライブラリ
    void LoadLibraryAsync()
    {
        List<string> libPaths;
        List<KeyValuePair<string, List<string>>> plPaths;
        ReadSavedLists(out libPaths, out plPaths);
        viewLabel.Text = "ライブラリを読み込み中…";
        UseWaitCursor = true;
        Task.Run(() =>
        {
            var entries = new List<SongEntry>();
            foreach (var p in libPaths)
                entries.Add(File.Exists(p) ? SongEntry.Load(p)
                    : new SongEntry { Path = p, Title = Path.GetFileNameWithoutExtension(p), Track = Path.GetFileNameWithoutExtension(p), Error = "ファイルが見つかりません" });
            return entries;
        }).ContinueWith(t =>
        {
            UseWaitCursor = false;
            if (t.IsFaulted) { Log("ライブラリの読み込みに失敗: " + t.Exception.GetBaseException().Message); }
            else foreach (var e in t.Result) AddToLibrary(e);
            foreach (var kv in plPaths)
            {
                var pl = new Playlist { Name = kv.Key };
                foreach (var p in kv.Value) { SongEntry e; if (byPath.TryGetValue(p, out e)) pl.Songs.Add(e); }
                playlists.Add(pl);
            }
            loaded = true;
            BuildTree();
            Log(string.Format("{0} 曲 / アルバム {1} / プレイリスト {2}。曲をダブルクリックか「▶ 再生」で MSX に送ります。",
                library.Count, library.Select(x => x.Album).Distinct().Count(), playlists.Count));
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    void AddToLibrary(SongEntry e)
    {
        if (byPath.ContainsKey(e.Path)) return;
        byPath[e.Path] = e;
        library.Add(e);
    }

    void AddPaths(IEnumerable<string> paths)
    {
        if (!loaded) { Log("ライブラリの読み込み中です。少し待ってから追加してください。"); return; }
        var files = new List<string>();
        foreach (var p in paths)
        {
            if (Directory.Exists(p))
                files.AddRange(Directory.GetFiles(p, "*.*", SearchOption.AllDirectories)
                    .Where(IsSongFile).OrderBy(f => f, StringComparer.OrdinalIgnoreCase));
            else if (File.Exists(p) && IsSongFile(p))
                files.Add(p);
        }
        if (files.Count == 0) return;
        var added = new List<SongEntry>();
        Cursor = Cursors.WaitCursor;
        try
        {
            foreach (var f in files)
            {
                SongEntry e;
                if (!byPath.TryGetValue(f, out e))
                {
                    e = SongEntry.Load(f);
                    AddToLibrary(e);
                    if (e.Error != null) Log(Path.GetFileName(f) + ": " + e.Error);
                    foreach (var w in e.Warnings) Log(Path.GetFileName(f) + ": " + w);
                }
                added.Add(e);
            }
        }
        finally { Cursor = Cursors.Default; }
        var pl = view as Playlist;
        if (pl != null) foreach (var e in added) if (!pl.Songs.Contains(e)) pl.Songs.Add(e);
        Log(files.Count + " 曲を追加しました" + (pl != null ? " (プレイリスト「" + pl.Name + "」にも追加)" : "") + "。");
        BuildTree();
        SaveAll();
    }

    static bool IsSongFile(string f)
    {
        string x = Path.GetExtension(f).ToLowerInvariant();
        return x == ".vgm" || x == ".vgz" || x == ".scm";
    }

    List<SongEntry> AlbumSongs(string album)
    {
        return library.Where(s => s.Album == album)
            .OrderBy(s => Path.GetFileName(s.Path), StringComparer.OrdinalIgnoreCase).ToList();
    }

    List<SongEntry> SelectedSongs()
    {
        return list.SelectedItems.Cast<ListViewItem>().Select(i => (SongEntry)i.Tag).ToList();
    }

    void AddFilesDialog()
    {
        using (var d = new OpenFileDialog { Multiselect = true, Filter = "曲ファイル (*.vgm;*.vgz;*.scm)|*.vgm;*.vgz;*.scm|すべてのファイル|*.*" })
            if (d.ShowDialog(this) == DialogResult.OK) AddPaths(d.FileNames);
    }

    void AddFolderDialog()
    {
        using (var d = new FolderBrowserDialog { Description = "VGM / VGZ / SCM の入ったフォルダ (サブフォルダも含む)" })
            if (d.ShowDialog(this) == DialogResult.OK) AddPaths(new[] { d.SelectedPath });
    }

    void RemoveFromLibrary()
    {
        var sel = SelectedSongs();
        if (sel.Count == 0) return;
        if (MessageBox.Show(this, sel.Count + " 曲をライブラリから削除しますか？ (プレイリストからも外れます。ファイル自体は消えません)",
                Text, MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        foreach (var s in sel)
        {
            library.Remove(s);
            byPath.Remove(s.Path);
            foreach (var pl in playlists) pl.Songs.RemoveAll(x => x == s);
            queue.Remove(s);
        }
        BuildTree();
        SaveAll();
    }

    // ------------------------------------------------------------------ プレイリスト
    void NewPlaylist(List<SongEntry> songs, string suggested = null)
    {
        string name = AskName("新しいプレイリスト", suggested ?? ("プレイリスト " + (playlists.Count + 1)));
        if (name == null) return;
        var pl = new Playlist { Name = UniqueName(name, null) };
        if (songs != null) pl.Songs.AddRange(songs);
        playlists.Add(pl);
        BuildTree(pl);
        SaveAll();
        Log("プレイリスト「" + pl.Name + "」を作りました" + (songs != null ? " (" + songs.Count + " 曲)" : "") + "。");
    }

    void RenamePlaylist(Playlist pl)
    {
        string name = AskName("名前を変更", pl.Name);
        if (name == null) return;
        pl.Name = UniqueName(name, pl);
        BuildTree(pl);
        SaveAll();
    }

    void DeletePlaylist(Playlist pl)
    {
        if (MessageBox.Show(this, "プレイリスト「" + pl.Name + "」を削除しますか？ (曲はライブラリに残ります)",
                Text, MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        playlists.Remove(pl);
        if (view == pl) view = "all";
        BuildTree();
        SaveAll();
    }

    void AddToPlaylist(Playlist pl, List<SongEntry> songs)
    {
        int n = 0;
        foreach (var s in songs) if (!pl.Songs.Contains(s)) { pl.Songs.Add(s); n++; }
        Log("「" + pl.Name + "」に " + n + " 曲を追加しました。");
        BuildTree();
        SaveAll();
    }

    void RemoveFromPlaylist()
    {
        var pl = view as Playlist;
        if (pl == null) return;
        foreach (var s in SelectedSongs()) pl.Songs.Remove(s);
        BuildTree();
        SaveAll();
    }

    void MoveSelected(int dir)
    {
        var pl = view as Playlist;
        if (pl == null || list.SelectedItems.Count != 1 || searchBox.Text.Length > 0) return;
        var s = (SongEntry)list.SelectedItems[0].Tag;
        int i = pl.Songs.IndexOf(s), j = i + dir;
        if (i < 0 || j < 0 || j >= pl.Songs.Count) return;
        pl.Songs[i] = pl.Songs[j]; pl.Songs[j] = s;
        ShowView();
        SelectSong(s);
        SaveAll();
    }

    string UniqueName(string name, Playlist self)
    {
        string n = name; int k = 2;
        while (playlists.Any(p => p != self && p.Name == n)) n = name + " (" + (k++) + ")";
        return n;
    }

    string AskName(string title, string initial)
    {
        using (var f = new Form
        {
            Text = title, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false,
            StartPosition = FormStartPosition.CenterParent, ClientSize = new Size(360, 96), Font = Font
        })
        {
            var tb = new TextBox { Text = initial, Location = new Point(12, 14), Width = 336 };
            var ok = new Button { Text = "OK", DialogResult = DialogResult.OK, Location = new Point(184, 56), Width = 78 };
            var cancel = new Button { Text = "キャンセル", DialogResult = DialogResult.Cancel, Location = new Point(270, 56), Width = 78 };
            f.Controls.AddRange(new Control[] { tb, ok, cancel });
            f.AcceptButton = ok; f.CancelButton = cancel;
            if (f.ShowDialog(this) != DialogResult.OK) return null;
            string n = tb.Text.Trim();
            return n.Length > 0 ? n : null;
        }
    }

    // ------------------------------------------------------------------ ツリーと一覧
    void BuildTree(object select = null)
    {
        object want = select ?? view ?? "all";
        tree.BeginUpdate();
        tree.Nodes.Clear();
        var all = tree.Nodes.Add("すべての曲 (" + library.Count + ")");
        all.Tag = "all";
        var albums = tree.Nodes.Add("アルバム");
        foreach (var g in library.GroupBy(s => s.Album).OrderBy(g => g.Key, StringComparer.CurrentCultureIgnoreCase))
        {
            var n = albums.Nodes.Add(g.Key + " (" + g.Count() + ")");
            n.Tag = "album:" + g.Key;
        }
        var pls = tree.Nodes.Add("プレイリスト");
        foreach (var pl in playlists)
        {
            var n = pls.Nodes.Add(pl.Name + " (" + pl.Songs.Count + ")");
            n.Tag = pl;
        }
        albums.Expand(); pls.Expand();
        TreeNode found = FindNode(tree.Nodes, want) ?? all;
        tree.EndUpdate();
        tree.SelectedNode = found;
        view = found.Tag;
        ShowView();
    }

    static TreeNode FindNode(TreeNodeCollection nodes, object tag)
    {
        foreach (TreeNode n in nodes)
        {
            if (n.Tag != null && (n.Tag == tag || (n.Tag is string && tag is string && (string)n.Tag == (string)tag))) return n;
            var c = FindNode(n.Nodes, tag);
            if (c != null) return c;
        }
        return null;
    }

    void OnTreeSelect()
    {
        var n = tree.SelectedNode;
        if (n == null || n.Tag == null) return;
        if (view == n.Tag) return;
        view = n.Tag;
        ShowView();
    }

    List<SongEntry> SongsOfView()
    {
        var pl = view as Playlist;
        if (pl != null) return pl.Songs.ToList();
        string v = view as string;
        if (v != null && v.StartsWith("album:")) return AlbumSongs(v.Substring(6));
        return library.OrderBy(s => s.Album, StringComparer.CurrentCultureIgnoreCase)
            .ThenBy(s => Path.GetFileName(s.Path), StringComparer.OrdinalIgnoreCase).ToList();
    }

    void ShowView()
    {
        var pl = view as Playlist;
        string v = view as string;
        bool album = v != null && v.StartsWith("album:");
        viewLabel.Text = pl != null ? "プレイリスト: " + pl.Name : album ? v.Substring(6) : "すべての曲";
        upBtn.Enabled = downBtn.Enabled = pl != null;
        string q = searchBox.Text.Trim();
        viewSongs = SongsOfView();
        if (q.Length > 0)
            viewSongs = viewSongs.Where(s => s.Title.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0
                || Path.GetFileName(s.Path).IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0).ToList();
        int top = list.TopItem != null ? list.TopItem.Index : 0;
        list.BeginUpdate();
        list.Items.Clear();
        foreach (var e in viewSongs)
        {
            var it = new ListViewItem(e == playing ? "▶" : "") { Tag = e };
            string name = album ? e.Track : e.Title;
            if (e.Error != null)
            {
                it.SubItems.Add(name + "  (" + e.Error + ")");
                it.SubItems.Add(""); it.SubItems.Add(""); it.SubItems.Add(""); it.SubItems.Add("");
                it.ForeColor = Color.Firebrick;
            }
            else
            {
                it.SubItems.Add(name);
                it.SubItems.Add(Time(e.Frames / 60.0));
                it.SubItems.Add(e.LoopFrame >= 0 ? Time(e.LoopFrame / 60.0) + "〜" : "なし");
                it.SubItems.Add(e.Chips);
                it.SubItems.Add((e.Data.Length / 1024.0).ToString("0.0") + "KB");
            }
            it.SubItems.Add(Path.GetFileName(e.Path));
            if (e == playing) it.Font = new Font(list.Font, FontStyle.Bold);
            list.Items.Add(it);
        }
        list.EndUpdate();
        if (list.Items.Count > 0) list.TopItem = list.Items[Math.Min(top, list.Items.Count - 1)];
    }

    void SelectSong(SongEntry s)
    {
        foreach (ListViewItem it in list.Items)
        {
            it.Selected = it.Tag == s;
            if (it.Selected) it.EnsureVisible();
        }
    }

    // 再生中マークだけを付け替える (一覧を作り直さないのでスクロール位置は動かない)
    void UpdateMarks(bool scroll)
    {
        foreach (ListViewItem it in list.Items)
        {
            bool p = it.Tag == playing;
            string mark = p ? "▶" : "";
            if (it.Text != mark) { it.Text = mark; it.Font = p ? new Font(list.Font, FontStyle.Bold) : list.Font; }
            if (p && scroll) list.TopItem = list.Items[Math.Max(0, it.Index - 1)];
        }
    }

    void OnDragEnter(object sender, DragEventArgs e)
    {
        if (e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy;
    }

    void OnDragDrop(object sender, DragEventArgs e)
    {
        var paths = e.Data.GetData(DataFormats.FileDrop) as string[];
        if (paths != null) AddPaths(paths);
    }

    void OnKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Control && e.KeyCode == Keys.F) { searchBox.Focus(); searchBox.SelectAll(); e.Handled = true; return; }
        if (hostBox.Focused || searchBox.Focused) return;
        if (e.KeyCode == Keys.Enter && list.Focused) { PlaySelected(); e.Handled = true; }
        else if (e.KeyCode == Keys.Delete && list.Focused)
        {
            if (view is Playlist) RemoveFromPlaylist(); else RemoveFromLibrary();
            e.Handled = true;
        }
    }

    // ------------------------------------------------------------------ 通信
    // ESERAMair は同時に 1 リクエストしか受けないので、通信は常に 1 つずつ
    string okHost;
    void RunNet(string what, Func<EseramClient, string> work, Action<string> done, Action failed = null)
    {
        if (busy) { Log("前の通信が終わるまでお待ちください。"); return; }
        string host = hostBox.Text;
        try { new EseramClient(host); }
        catch (Exception ex) { Log(ex.Message); return; }
        busy = true;
        UseWaitCursor = true;
        string picked = host;
        Task.Run(() =>
        {
            // IP アドレスでつながらなければ eseram.local に切り替える (IP は DHCP で変わるため)。
            //  一度つながったアドレスは確かめ直さない (通信を増やさないため)
            if (host != okHost)
            {
                string p = null;
                try { p = EseramClient.PickHost(host); } catch (Exception) { }
                if (p != null) picked = p;
            }
            return work(new EseramClient(picked));
        }).ContinueWith(t =>
        {
            busy = false;
            UseWaitCursor = false;
            if (picked != host && hostBox.Text == host)
            {
                hostBox.Text = picked;
                Log(host + " につながらないので、" + picked + " にしました (ESERAMair の IP は変わることがあります)");
                SaveAll();
            }
            okHost = t.IsFaulted ? null : picked;     // 失敗したら次は確かめ直す
            if (t.IsFaulted)
            {
                var ex = t.Exception.GetBaseException();
                Log(what + ": " + ex.Message);
                connLabel.Text = "✖ 接続できません";
                connLabel.ForeColor = Color.Firebrick;
                if (failed != null) failed();
                return;
            }
            if (connLabel.Text.StartsWith("✖"))     // 前の失敗の表示を消す
            {
                connLabel.Text = "● 接続OK";
                connLabel.ForeColor = Color.SeaGreen;
            }
            if (done != null) done(t.Result);
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    void CheckConnection()
    {
        RunNet("接続確認", c =>
        {
            var st = new JavaScriptSerializer().DeserializeObject(c.Status()) as Dictionary<string, object>;
            var files = c.ListFiles();
            var req = c.GetRequest();
            string free = (st != null && st.ContainsKey("free_size")) ? (Convert.ToInt64(st["free_size"]) / 1024) + "KB" : "?";
            bool player = files.Any(f => f.Equals("AIRDECK.BIN", StringComparison.OrdinalIgnoreCase));
            return string.Format("{0}|空き {1} / ファイル {2} 個 / MSX側プレイヤー: {3} / AIRDECK.REQ: {4}",
                player ? "1" : "0", free, files.Count, player ? "あり" : "なし", req.Text ?? "(なし)");
        }, r =>
        {
            bool player = r.StartsWith("1");
            connLabel.Text = player ? "● 接続OK" : "● 接続OK (MSX側の準備が必要)";
            connLabel.ForeColor = player ? Color.SeaGreen : Color.DarkOrange;
            Log("接続OK: " + r.Substring(2));
        });
    }

    // 曲を送る。q = 再生の範囲 (このリストの中を前/次・連続再生で進む)
    // auto = 連続再生で自動的に進んだとき。送れなかったら連続再生をオフにする
    // (つながらないまま送り直し続けないように)
    void PlaySong(SongEntry e, List<SongEntry> q, bool scroll, bool auto = false)
    {
        if (e == null) return;
        if (e.Error != null) { Log("再生できません: " + e.Title + " (" + e.Error + ")"); return; }
        Log("送信中: " + e.Title);
        Action failed = null;
        if (auto) failed = () =>
        {
            autoNext.Checked = false;
            Log("曲を送れなかったので、連続再生をオフにしました。ESERAMair につながるようになったら、もう一度オンにしてください。");
            UpdateNowPlaying();
        };
        RunNet("再生", c => c.Play(e.Data, msg => Log(msg)), name =>
        {
            playing = e;
            queue = q;
            playStart = DateTime.Now;
            playLength = e.PlaySeconds((int)loopCount.Value);
            UpdateMarks(scroll);
            UpdateNowPlaying();
            Log("再生依頼: " + e.Title + " (" + name + ")。MSX は 2 秒以内に始めます。");
        }, failed);
    }

    void PlaySelected()
    {
        if (list.SelectedItems.Count > 0) PlaySong((SongEntry)list.SelectedItems[0].Tag, viewSongs.ToList(), false);
        else if (viewSongs.Count > 0) PlaySong(viewSongs[0], viewSongs.ToList(), true);
    }

    SongEntry Neighbor(int dir)
    {
        var q = queue != null && queue.Count > 0 ? queue : viewSongs;
        if (q.Count == 0) return null;
        int start = playing != null ? q.IndexOf(playing) : -1;
        if (start < 0) start = dir > 0 ? -1 : 0;
        for (int n = 1; n <= q.Count; n++)
        {
            int i = ((start + dir * n) % q.Count + q.Count) % q.Count;
            if (q[i].Error == null) return q[i];
        }
        return null;
    }

    void PlayRelative(int dir, bool auto = false)
    {
        var q = queue != null && queue.Count > 0 ? queue : viewSongs.ToList();
        PlaySong(Neighbor(dir), q, true, auto);
    }

    void StopPlayback()
    {
        RunNet("停止", c => { c.Stop(); return ""; }, r =>
        {
            playing = null;
            UpdateMarks(false);
            UpdateNowPlaying();
            Log("停止を依頼しました。");
        });
    }

    void UpdateNowPlaying()
    {
        if (playing == null)
        {
            npGame.Text = "";
            npTitle.Text = "停止中";
            npTime.Text = "";
            npBar.Value = 0;
            npNext.Text = "";
            return;
        }
        npGame.Text = playing.Game.Length > 0 ? playing.Game : playing.Album;
        npTitle.Text = playing.Track;
        var next = Neighbor(1);
        npNext.Text = next != null && next != playing ? "次: " + next.Title + (autoNext.Checked ? "" : "  (連続再生オフ)") : "";
    }

    void OnTick()
    {
        if (playing == null) return;
        double el = (DateTime.Now - playStart).TotalSeconds;
        double len = playing.Frames / 60.0;
        if (autoNext.Checked)
        {
            npTime.Text = Time(el) + " / " + Time(playLength);
            npBar.Value = playLength > 0 ? el / playLength : 0;
            if (el >= playLength + 1 && !busy) PlayRelative(1, true);
        }
        else if (playing.LoopFrame >= 0)
        {
            // ループ曲: 1 周目は曲の長さ、それ以降はループ部分の中の位置
            double lp = playing.LoopFrame / 60.0;
            double pos = el <= len ? el : lp + (el - len) % Math.Max(0.1, len - lp);
            npTime.Text = Time(el) + " / " + Time(len) + (el > len ? " ↻" : "");
            npBar.Value = len > 0 ? pos / len : 0;
        }
        else
        {
            npTime.Text = (el > len ? "終了" : Time(el)) + " / " + Time(len);
            npBar.Value = len > 0 ? el / len : 0;
        }
    }

    // ------------------------------------------------------------------ MSX 側の準備
    void SetupMsx()
    {
        byte[] bin;
        using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("AIRDECK.BIN"))
        {
            if (s == null) { Log("AIRDECK.BIN が exe に含まれていません。build.ps1 で作り直してください。"); return; }
            bin = new byte[s.Length];
            s.Read(bin, 0, bin.Length);
        }
        int slot;
        if (!AskSlot(out slot)) return;
        setupSlot = slot;
        RunNet("MSX側の準備", c => c.AutoexecState(), r =>
        {
            // 利用者が作った AUTOEXEC.BAS があるときだけ確認する (AUTOEXEC.BAK として残してから書き込む)
            if (r == "other" && MessageBox.Show(this,
                    "ESERAMair に別の AUTOEXEC.BAS があります。\n" +
                    "AUTOEXEC.BAK という名前で残してから、このアプリ用の AUTOEXEC.BAS を書き込みますか？\n" +
                    "(元に戻すときは、ESERAMair のブラウザ画面で AUTOEXEC.BAK を AUTOEXEC.BAS に名前を戻してください)",
                    Text, MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK)
                return;
            RunNet("MSX側の準備", c => c.Setup(bin, slot) ?? "", r2 =>
            {
                if (r2 == "SHELF")
                    Log("AIRDECK.BIN を書き込み、AirDesk のランチャーに AirDeck を登録しました。MSX のランチャーから起動してください。");
                else
                {
                    if (r2.Length > 0) Log("元の AUTOEXEC.BAS を " + r2 + " として残しました。");
                    Log("AIRDECK.BIN と AUTOEXEC.BAS を書き込みました。MSX を再起動してください。");
                }
                connLabel.Text = "● 接続OK";
                connLabel.ForeColor = Color.SeaGreen;
            });
        });
    }

    bool AskSlot(out int slot)
    {
        var names = new[] { "スロット1", "スロット2", "スロット1-0", "スロット1-1", "スロット1-2", "スロット1-3",
                            "スロット2-0", "スロット2-1", "スロット2-2", "スロット2-3", "自動検出" };
        var values = new[] { 1, 2, 0x81, 0x85, 0x89, 0x8D, 0x82, 0x86, 0x8A, 0x8E, 0xFF };
        using (var f = new Form
        {
            Text = "MSX側を準備", FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false,
            StartPosition = FormStartPosition.CenterParent, ClientSize = new Size(400, 170), Font = Font
        })
        {
            f.Controls.Add(new Label
            {
                Text = "MSX側プレイヤー (AIRDECK.BIN) を ESERAMair に書き込みます。\n"
                     + "AirDesk のランチャーがあればランチャーに登録し、なければ\n起動時に自動実行する AUTOEXEC.BAS を書き込みます。",
                Location = new Point(12, 12), AutoSize = true
            });
            f.Controls.Add(new Label { Text = "SCC カートのスロット:", Location = new Point(12, 82), AutoSize = true });
            var cb = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(150, 78), Width = 120 };
            cb.Items.AddRange(names);
            int cur = Array.IndexOf(values, setupSlot);
            cb.SelectedIndex = cur >= 0 ? cur : 1;
            f.Controls.Add(cb);
            var ok = new Button { Text = "書き込む", DialogResult = DialogResult.OK, Location = new Point(216, 128), Width = 80 };
            var cancel = new Button { Text = "キャンセル", DialogResult = DialogResult.Cancel, Location = new Point(304, 128), Width = 80 };
            f.Controls.Add(ok); f.Controls.Add(cancel);
            f.AcceptButton = ok; f.CancelButton = cancel;
            slot = 2;
            if (f.ShowDialog(this) != DialogResult.OK) return false;
            slot = values[cb.SelectedIndex];
            return true;
        }
    }

    // ------------------------------------------------------------------ 保存と読み込み
    //  settings.txt  : 接続先などの設定
    //  library.txt   : ライブラリの曲のパス
    //  playlists\*.m3u : プレイリスト (1 行目 #EXTM3U、2 行目 #NAME:名前、以降パス)
    void LoadSettings()
    {
        try
        {
            if (!File.Exists(SettingsFile)) return;
            foreach (var line in File.ReadAllLines(SettingsFile, Encoding.UTF8))
            {
                int eq = line.IndexOf('=');
                if (eq < 0) continue;
                string k = line.Substring(0, eq), v = line.Substring(eq + 1);
                if (k == "host") { if (v.Trim().Length > 0) hostBox.Text = v; }
                else if (k == "auto") autoNext.Checked = v == "1";
                else if (k == "loops") { int n; if (int.TryParse(v, out n) && n >= 1 && n <= 9) loopCount.Value = n; }
                else if (k == "slot") { int n; if (int.TryParse(v, out n)) setupSlot = n; }
            }
        }
        catch (Exception ex) { Log("設定の読み込みに失敗: " + ex.Message); }
    }

    static List<string> ReadM3u(string file, out string name)
    {
        name = Path.GetFileNameWithoutExtension(file);
        var paths = new List<string>();
        foreach (var l in File.ReadAllLines(file, Encoding.UTF8))
        {
            if (l.StartsWith("#NAME:")) name = l.Substring(6);
            else if (l.Length > 0 && !l.StartsWith("#")) paths.Add(l);
        }
        return paths;
    }

    void ReadSavedLists(out List<string> libPaths, out List<KeyValuePair<string, List<string>>> plPaths)
    {
        libPaths = new List<string>();
        plPaths = new List<KeyValuePair<string, List<string>>>();
        try
        {
            if (File.Exists(LibraryFile))
                libPaths = File.ReadAllLines(LibraryFile, Encoding.UTF8).Where(l => l.Length > 0).ToList();
            if (Directory.Exists(PlaylistDir))
                foreach (var f in Directory.GetFiles(PlaylistDir, "*.m3u").OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    string name;
                    var p = ReadM3u(f, out name);
                    plPaths.Add(new KeyValuePair<string, List<string>>(name, p));
                }
            // 前の版の playlist.m3u は、ライブラリとプレイリスト「メイン」に引き継ぐ
            if (!File.Exists(LibraryFile) && File.Exists(OldPlaylistFile))
            {
                string dummy;
                var p = ReadM3u(OldPlaylistFile, out dummy);
                libPaths.AddRange(p);
                if (p.Count > 0) plPaths.Add(new KeyValuePair<string, List<string>>("メイン", p));
            }
        }
        catch (Exception ex) { Log("ライブラリの読み込みに失敗: " + ex.Message); }
    }

    void SaveAll()
    {
        try
        {
            Directory.CreateDirectory(SettingsDir);
            File.WriteAllLines(SettingsFile, new[]
            {
                "host=" + hostBox.Text.Trim(),
                "auto=" + (autoNext.Checked ? "1" : "0"),
                "loops=" + loopCount.Value,
                "slot=" + setupSlot
            }, Encoding.UTF8);
            File.WriteAllLines(LibraryFile, library.Select(s => s.Path), Encoding.UTF8);
            Directory.CreateDirectory(PlaylistDir);
            foreach (var f in Directory.GetFiles(PlaylistDir, "*.m3u")) File.Delete(f);
            for (int i = 0; i < playlists.Count; i++)
            {
                var pl = playlists[i];
                File.WriteAllLines(Path.Combine(PlaylistDir, string.Format("{0:D3}.m3u", i + 1)),
                    new[] { "#EXTM3U", "#NAME:" + pl.Name }.Concat(pl.Songs.Select(s => s.Path)), Encoding.UTF8);
            }
        }
        catch (Exception ex) { Log("保存に失敗: " + ex.Message); }
    }
}

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        if (args.Length >= 2 && args[0] == "--data") MainForm.SettingsDir = args[1];
        else MainForm.MigrateOldSettings();
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new MainForm());
    }
}
