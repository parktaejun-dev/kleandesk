param([switch]$NoUI, [switch]$BuildOnly, [switch]$RunPdfWorker, [switch]$WidgetOnly, [switch]$CreateShortcut)
$script:EntryScript=$PSCommandPath
$script:NativeTextSource=@'
// Windows 기본 COM/.NET만 사용하는 제한된 본문 추출기. 문서 수정·매크로 실행 없음.
using System;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using Microsoft.Win32;
public static class OfflineDocumentText {
    const int Limit=4194304, Characters=20000;
    [ComImport,Guid("0000000B-0000-0000-C000-000000000046"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IStorage {
        [PreserveSig] int CreateStream([MarshalAs(UnmanagedType.LPWStr)] string name,uint mode,uint r1,uint r2,out IStream stream);
        [PreserveSig] int OpenStream([MarshalAs(UnmanagedType.LPWStr)] string name,IntPtr reserved,uint mode,uint r2,out IStream stream);
        [PreserveSig] int CreateStorage([MarshalAs(UnmanagedType.LPWStr)] string name,uint mode,uint r1,uint r2,out IStorage storage);
        [PreserveSig] int OpenStorage([MarshalAs(UnmanagedType.LPWStr)] string name,IStorage priority,uint mode,IntPtr exclude,uint reserved,out IStorage storage);
    }
    [DllImport("ole32.dll",CharSet=CharSet.Unicode)]
    static extern int StgOpenStorage(string name,IStorage priority,uint mode,IntPtr exclude,uint reserved,out IStorage storage);
    static void Release(object o) { if(o!=null && Marshal.IsComObject(o)) Marshal.ReleaseComObject(o); }
    static byte[] StreamBytes(IStorage storage,string name) {
        IStream stream=null; int hr=storage.OpenStream(name,IntPtr.Zero,0x10,0,out stream);
        if(hr<0) Marshal.ThrowExceptionForHR(hr);
        IntPtr read=Marshal.AllocHGlobal(4);
        try {
            System.Runtime.InteropServices.ComTypes.STATSTG stat; stream.Stat(out stat,1);
            if(stat.cbSize<0 || stat.cbSize>Limit) throw new InvalidDataException("HWP 스트림 4MB 제한 초과");
            using(var output=new MemoryStream()) {
                byte[] buffer=new byte[65536];
                while(true) {
                    stream.Read(buffer,buffer.Length,read); int n=Marshal.ReadInt32(read);
                    if(n<=0) break;
                    if(output.Length+n>Limit) throw new InvalidDataException("HWP 스트림 제한 초과");
                    output.Write(buffer,0,n);
                }
                return output.ToArray();
            }
        } finally { Marshal.FreeHGlobal(read); Release(stream); }
    }
    static byte[] Inflate(byte[] data) {
        using(var input=new MemoryStream(data)) using(var deflate=new DeflateStream(input,CompressionMode.Decompress)) using(var output=new MemoryStream()) {
            byte[] buffer=new byte[65536]; int n;
            while((n=deflate.Read(buffer,0,buffer.Length))>0) {
                if(output.Length+n>Limit) throw new InvalidDataException("HWP 압축 해제 4MB 제한 초과");
                output.Write(buffer,0,n);
            }
            return output.ToArray();
        }
    }
    public static string ReadHwp(string path) {
        IStorage root=null,body=null;
        try {
            int hr=StgOpenStorage(path,null,0x20,IntPtr.Zero,0,out root);
            if(hr<0) throw new InvalidDataException("HWP 5.x 복합 문서 형식이 아니거나 접근할 수 없습니다.");
            byte[] header=StreamBytes(root,"FileHeader");
            if(header.Length<40 || Encoding.ASCII.GetString(header,0,17)!="HWP Document File" || header[35]!=5) throw new InvalidDataException("지원하지 않는 HWP 버전 (5.x만 지원)");
            uint flags=BitConverter.ToUInt32(header,36);
            if((flags & (2|4|16|256|1024))!=0) throw new InvalidDataException("암호·배포용·DRM HWP는 지원하지 않습니다.");
            hr=root.OpenStorage("BodyText",null,0x10,IntPtr.Zero,0,out body);
            if(hr<0) throw new InvalidDataException("HWP BodyText 스트림이 없습니다.");
            var text=new StringBuilder(); long total=0;
            for(int section=0;section<256 && text.Length<Characters;section++) {
                byte[] bytes;
                try { bytes=StreamBytes(body,"Section"+section); }
                catch(COMException e) { if(e.ErrorCode==unchecked((int)0x80030002)) break; throw; }
                if((flags&1)!=0) bytes=Inflate(bytes);
                total+=bytes.Length;
                if(total>Limit) throw new InvalidDataException("HWP 본문 전체 4MB 제한 초과");
                int pos=0;
                while(pos+4<=bytes.Length && text.Length<Characters) {
                    uint record=BitConverter.ToUInt32(bytes,pos); pos+=4;
                    int tag=(int)(record&1023),length=(int)(record>>20);
                    if(length==4095) { if(pos+4>bytes.Length) throw new InvalidDataException("HWP 레코드 손상"); uint extended=BitConverter.ToUInt32(bytes,pos); pos+=4; if(extended>Limit) throw new InvalidDataException("HWP 레코드 제한 초과"); length=(int)extended; }
                    if(length<0 || length>bytes.Length-pos) throw new InvalidDataException("HWP 레코드 범위 오류");
                    if(tag==67) {
                        if((length&1)!=0) throw new InvalidDataException("HWP 텍스트 길이 오류");
                        for(int i=0;i<length && text.Length<Characters;i+=2) {
                            char c=(char)BitConverter.ToUInt16(bytes,pos+i);
                            if(c>=32) text.Append(c);
                            else if(c==10 || c==13) text.Append('\n');
                            else if((c>=1 && c<=9) || c==11 || c==12 || (c>=14 && c<=23)) { text.Append(' '); i+=14; }
                            else text.Append(' ');
                        }
                        text.Append(' ');
                    }
                    pos+=length;
                }
            }
            string result=text.ToString(); return result.Length>Characters?result.Substring(0,Characters):result;
        } finally { Release(body); Release(root); }
    }
    [StructLayout(LayoutKind.Sequential)] struct PropertySpec { public uint kind; public IntPtr value; }
    [StructLayout(LayoutKind.Sequential)] struct FullPropertySpec { public Guid propertySet; public PropertySpec property; }
    [StructLayout(LayoutKind.Sequential)] struct Chunk { public uint id,breakType,flags,locale; public FullPropertySpec attribute; public uint source,start,length; }
    [ComImport,Guid("89BCB740-6119-101A-BCB7-00DD010655AF"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFilter {
        [PreserveSig] int Init(uint flags,uint count,IntPtr attrs,out uint outputFlags);
        [PreserveSig] int GetChunk(out Chunk chunk);
        [PreserveSig] int GetText(ref uint count,IntPtr text);
        [PreserveSig] int GetValue(ref IntPtr value);
        [PreserveSig] int BindRegion(IntPtr region,ref Guid iid,out IntPtr result);
    }
    [DllImport("query.dll",CharSet=CharSet.Unicode)]
    static extern int LoadIFilter(string path,IntPtr outer,[MarshalAs(UnmanagedType.Interface)] out IFilter filter);
    [ComImport,Guid("00000109-0000-0000-C000-000000000046"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistStream {
        void GetClassID(out Guid id);
        [PreserveSig] int IsDirty();
        void Load(IStream stream);
        void Save(IStream stream,[MarshalAs(UnmanagedType.Bool)] bool clear);
        void GetSizeMax(out ulong size);
    }
    [DllImport("shlwapi.dll",CharSet=CharSet.Unicode)]
    static extern int SHCreateStreamOnFileEx(string path,uint mode,uint attributes,[MarshalAs(UnmanagedType.Bool)] bool create,IStream template,out IStream stream);
    static IFilter LoadStreamFilter(string path,out IStream input) {
        input=null; string handler,clsid;
        using(var key=Registry.ClassesRoot.OpenSubKey(Path.GetExtension(path)+@"\PersistentHandler")) { handler=key==null?null:key.GetValue(null) as string; }
        if(String.IsNullOrEmpty(handler)) throw new InvalidOperationException("PDF 본문 필터가 등록되어 있지 않습니다.");
        using(var key=Registry.ClassesRoot.OpenSubKey(@"CLSID\"+handler+@"\PersistentAddinsRegistered\{89BCB740-6119-101A-BCB7-00DD010655AF}")) { clsid=key==null?null:key.GetValue(null) as string; }
        if(String.IsNullOrEmpty(clsid)) throw new InvalidOperationException("PDF 본문 필터 CLSID가 등록되어 있지 않습니다.");
        object instance=Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid(clsid),true));
        try {
            var filter=(IFilter)instance;
            var persist=instance as IPersistStream;
            if(persist==null) throw new InvalidOperationException("PDF 필터가 스트림 읽기를 지원하지 않습니다.");
            Marshal.ThrowExceptionForHR(SHCreateStreamOnFileEx(path,0x20,0,false,null,out input));
            persist.Load(input); return filter;
        } catch { Release(instance); throw; }
    }
    public static string ReadFilter(string path) {
        IFilter filter=null; IStream input=null;
        try {
            int hr=LoadIFilter(path,IntPtr.Zero,out filter);
            if(hr<0 || filter==null) { Release(filter); filter=null; filter=LoadStreamFilter(path,out input); }
            uint flags; hr=filter.Init(0x01|0x02|0x04|0x08,0,IntPtr.Zero,out flags);
            if(hr<0) throw new InvalidDataException("PDF 필터 초기화 실패: 0x"+hr.ToString("X8"));
            var result=new StringBuilder();
            for(int chunks=0;chunks<10000 && result.Length<Characters;chunks++) {
                Chunk chunk; hr=filter.GetChunk(out chunk);
                if(hr==unchecked((int)0x80041700)) break;
                if(hr<0) throw new InvalidDataException("PDF 청크 읽기 실패: 0x"+hr.ToString("X8"));
                if((chunk.flags&1)==0) continue;
                for(int calls=0;calls<10000 && result.Length<Characters;calls++) {
                    uint requested=(uint)Math.Min(4096,Characters-result.Length),size=requested;
                    IntPtr buffer=Marshal.AllocHGlobal((int)(requested+1)*2); string value;
                    try {
                        hr=filter.GetText(ref size,buffer);
                        if(size>requested) throw new InvalidDataException("PDF 필터 반환 길이 오류");
                        value=hr>=0?Marshal.PtrToStringUni(buffer,(int)size):"";
                    } finally { Marshal.FreeHGlobal(buffer); }
                    if(hr<0) { if(hr!=unchecked((int)0x80041701) && hr!=unchecked((int)0x80041705)) throw new InvalidDataException("PDF 텍스트 읽기 실패: 0x"+hr.ToString("X8")); break; }
                    int take=Math.Min(value.Length,Characters-result.Length); result.Append(value,0,take);
                    if(hr==0x00041709 || size==0) break;
                }
                result.Append(' ');
            }
            string text=result.ToString(); return text.Length>Characters?text.Substring(0,Characters):text;
        } finally { Release(filter); Release(input); }
    }
}

// Windows 8 이상: 명시적으로 휴지통 삭제를 요청합니다. 연결 경로는 호출 전에 검사합니다.
public static class SafeRecycle {
    [ComImport,Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItem { }
    [ComImport,Guid("947AAB5F-0A5C-4C13-B4D6-4BF7836FC9F8"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileOperation {
        [PreserveSig] int Advise(IntPtr sink,out uint cookie);
        [PreserveSig] int Unadvise(uint cookie);
        [PreserveSig] int SetOperationFlags(uint flags);
        [PreserveSig] int SetProgressMessage([MarshalAs(UnmanagedType.LPWStr)] string message);
        [PreserveSig] int SetProgressDialog(IntPtr dialog);
        [PreserveSig] int SetProperties(IntPtr properties);
        [PreserveSig] int SetOwnerWindow(IntPtr window);
        [PreserveSig] int ApplyPropertiesToItem(IShellItem item);
        [PreserveSig] int ApplyPropertiesToItems(IntPtr items);
        [PreserveSig] int RenameItem(IShellItem item,[MarshalAs(UnmanagedType.LPWStr)] string name,IntPtr sink);
        [PreserveSig] int RenameItems(IntPtr items,[MarshalAs(UnmanagedType.LPWStr)] string name);
        [PreserveSig] int MoveItem(IShellItem item,IShellItem folder,[MarshalAs(UnmanagedType.LPWStr)] string name,IntPtr sink);
        [PreserveSig] int MoveItems(IntPtr items,IShellItem folder);
        [PreserveSig] int CopyItem(IShellItem item,IShellItem folder,[MarshalAs(UnmanagedType.LPWStr)] string name,IntPtr sink);
        [PreserveSig] int CopyItems(IntPtr items,IShellItem folder);
        [PreserveSig] int DeleteItem(IShellItem item,IntPtr sink);
        [PreserveSig] int DeleteItems(IntPtr items);
        [PreserveSig] int NewItem(IShellItem folder,uint attributes,[MarshalAs(UnmanagedType.LPWStr)] string name,[MarshalAs(UnmanagedType.LPWStr)] string template,IntPtr sink);
        [PreserveSig] int PerformOperations();
        [PreserveSig] int GetAnyOperationsAborted([MarshalAs(UnmanagedType.Bool)] out bool aborted);
    }
    [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
    static extern int SHCreateItemFromParsingName(string path,IntPtr context,ref Guid iid,out IShellItem item);
    public static void Send(string path) { Send(path,IntPtr.Zero); }
    public static void Send(string path,IntPtr owner) {
        IFileOperation operation=null; IShellItem item=null;
        try {
            operation=(IFileOperation)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("3AD05575-8857-4850-9277-11B85BDB8E09"),true));
            if(owner!=IntPtr.Zero) Marshal.ThrowExceptionForHR(operation.SetOwnerWindow(owner));
            // RECYCLEONDELETE | EARLYFAILURE | WANTNUKEWARNING | NO_CONNECTED_ELEMENTS |
            // NOERRORUI | NOCONFIRMATION | SILENT. 영구 삭제의 별도 경고는 숨기지 않습니다.
            Marshal.ThrowExceptionForHR(operation.SetOperationFlags(0x00186414));
            Guid iid=new Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE");
            Marshal.ThrowExceptionForHR(SHCreateItemFromParsingName(path,IntPtr.Zero,ref iid,out item));
            Marshal.ThrowExceptionForHR(operation.DeleteItem(item,IntPtr.Zero));
            Marshal.ThrowExceptionForHR(operation.PerformOperations());
            bool aborted; Marshal.ThrowExceptionForHR(operation.GetAnyOperationsAborted(out aborted));
            if(aborted) throw new IOException("휴지통 보내기가 중단되었습니다.");
            if(File.Exists(path) || Directory.Exists(path)) throw new IOException("일부 항목이 남아 있습니다. 사용 중인 파일과 권한을 확인하세요.");
        } finally {
            if(item!=null) Marshal.ReleaseComObject(item);
            if(operation!=null) Marshal.ReleaseComObject(operation);
        }
    }
}

// 유사 검사: Windows 기본 SQLite로 특징·결과를 디스크에 저장합니다.
// 공통 순서의 prefix + 길이 필터 뒤 전체 Jaccard를 검증하며 후보 수를 자르지 않습니다.
public sealed class LocalSimilarityStore : IDisposable {
    const string Lib="winsqlite3.dll";
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Progress(IntPtr p);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] path,out IntPtr db,int flags,IntPtr vfs);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close_v2(IntPtr db);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db,byte[] sql,int bytes,out IntPtr stmt,IntPtr tail);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr stmt);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr stmt);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_reset(IntPtr stmt);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_int64(IntPtr s,int i,long v);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_double(IntPtr s,int i,double v);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr s,int i,byte[] text,int len,IntPtr destroy);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_blob(IntPtr s,int i,byte[] data,int len,IntPtr destroy);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern long sqlite3_column_int64(IntPtr s,int i);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern double sqlite3_column_double(IntPtr s,int i);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr s,int i);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_blob(IntPtr s,int i);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_column_bytes(IntPtr s,int i);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern long sqlite3_last_insert_rowid(IntPtr db);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_changes(IntPtr db);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_errmsg(IntPtr db);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)] [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)] static extern void sqlite3_progress_handler(IntPtr db,int n,Progress fn,IntPtr data);
    IntPtr db; Progress progress; Func<bool> cancel; Exception progressError;
    public string WorkPath {get;private set;}
    public long PairCount {get;private set;}
    public long DocumentCount {get;private set;}
    static readonly IntPtr Transient=new IntPtr(-1);
    static byte[] Utf8(string s){return Encoding.UTF8.GetBytes(s+"\0");}
    static string Text(IntPtr s,int i){int n=sqlite3_column_bytes(s,i);byte[] b=new byte[n];if(n>0)Marshal.Copy(sqlite3_column_text(s,i),b,0,n);return Encoding.UTF8.GetString(b);}
    void Check(int code){if(code==9){if(progressError!=null)throw new InvalidOperationException("검사 중 오류",progressError);throw new OperationCanceledException("검사를 중지했습니다.");}if(code!=0 && code!=100 && code!=101)throw new IOException("유사 검사 작업 저장소 오류 ("+code+"): "+Marshal.PtrToStringAnsi(sqlite3_errmsg(db)));}
    sealed class Statement:IDisposable {
        public IntPtr Handle; LocalSimilarityStore owner;
        public Statement(LocalSimilarityStore o,string sql){owner=o;o.Check(sqlite3_prepare_v2(o.db,Utf8(sql),-1,out Handle,IntPtr.Zero));}
        public void Number(int n,long v){owner.Check(sqlite3_bind_int64(Handle,n,v));}
        public void Real(int n,double v){owner.Check(sqlite3_bind_double(Handle,n,v));}
        public void String(int n,string v){byte[] b=Utf8(v);owner.Check(sqlite3_bind_text(Handle,n,b,b.Length-1,Transient));}
        public void Blob(int n,byte[] b){owner.Check(sqlite3_bind_blob(Handle,n,b,b.Length,Transient));}
        public int Step(){int r=sqlite3_step(Handle);owner.Check(r);return r;}
        public void Reset(){owner.Check(sqlite3_reset(Handle));}
        public void Dispose(){if(Handle!=IntPtr.Zero){sqlite3_finalize(Handle);Handle=IntPtr.Zero;}}
    }
    void Exec(string sql){using(var s=new Statement(this,sql)){s.Step();}}
    public LocalSimilarityStore(){
        WorkPath=Path.Combine(Path.GetTempPath(),"FileCleaner_Similarity_"+Guid.NewGuid().ToString("N")+".db");
        try{
            Check(sqlite3_open_v2(Utf8(WorkPath),out db,6,IntPtr.Zero));
            progress=delegate(IntPtr unused){try{return cancel!=null && cancel()?1:0;}catch(Exception e){progressError=e;return 1;}};
            sqlite3_progress_handler(db,4000,progress,IntPtr.Zero);
            Exec("PRAGMA cache_size=-8192");Exec("PRAGMA temp_store=FILE");Exec("PRAGMA journal_mode=WAL");Exec("PRAGMA synchronous=NORMAL");
            Exec("CREATE TABLE docs(id INTEGER PRIMARY KEY,path TEXT NOT NULL UNIQUE,bytes INTEGER,ticks INTEGER,kind TEXT,n INTEGER,features BLOB)");
            Exec("CREATE TABLE postings(token INTEGER,doc INTEGER,PRIMARY KEY(token,doc)) WITHOUT ROWID");
            Exec("CREATE TEMP TABLE querytokens(token INTEGER PRIMARY KEY)");
            Exec("CREATE TABLE pairs(id INTEGER PRIMARY KEY,a INTEGER,b INTEGER,score REAL)");Exec("CREATE INDEX pairs_a ON pairs(a)");Exec("CREATE INDEX pairs_b ON pairs(b)");
        }catch{Dispose();throw;}
    }
    static long[] Tokens(string text){
        text=System.Text.RegularExpressions.Regex.Replace(text.Normalize().ToLowerInvariant(),@"\s+"," ").Trim();
        var tokens=new System.Collections.Generic.HashSet<long>();
        for(int i=0;i+2<text.Length;i++)tokens.Add(((long)text[i]<<32)|((long)text[i+1]<<16)|text[i+2]);
        long[] values=new long[tokens.Count];tokens.CopyTo(values);Array.Sort(values);return values;
    }
    static double Jaccard(long[] a,long[] b){int x=0,y=0,hit=0;while(x<a.Length && y<b.Length){if(a[x]==b[y]){hit++;x++;y++;}else if(a[x]<b[y])x++;else y++;}return hit/(double)(a.Length+b.Length-hit);}
    static long[] Decode(IntPtr stmt,int column){int n=sqlite3_column_bytes(stmt,column);if(n%8!=0)throw new InvalidDataException("특징 기록 손상");byte[] b=new byte[n];if(n>0)Marshal.Copy(sqlite3_column_blob(stmt,column),b,0,n);long[] a=new long[n/8];Buffer.BlockCopy(b,0,a,0,n);return a;}
    public void AddText(string path,long bytes,long ticks,string kind,string text,Func<bool> cancellation){long[] features=Tokens(text);if(features.Length==0)throw new InvalidDataException("비교할 글이 부족합니다.");int n=features.Length-(int)Math.Ceiling(features.Length*0.8)+1;long[] prefix=new long[n];Array.Copy(features,prefix,n);Add(path,bytes,ticks,kind,features,prefix,false,cancellation);}
    public void AddImage(string path,long bytes,long ticks,ulong hash,Func<bool> cancellation){long[] keys=new long[8];for(int i=0;i<8;i++)keys[i]=((long)i<<8)|(long)((hash>>(i*8))&255);Add(path,bytes,ticks,"P",new long[]{unchecked((long)hash)},keys,true,cancellation);}
    void Add(string path,long bytes,long ticks,string kind,long[] features,long[] keys,bool image,Func<bool> cancellation){
        bool committed=false;long added=0;cancel=cancellation;progressError=null;
        try{
            if(cancel!=null && cancel())throw new OperationCanceledException();
            Exec("BEGIN IMMEDIATE");Exec("DELETE FROM querytokens");
            using(var q=new Statement(this,"INSERT INTO querytokens VALUES(?)")){foreach(long token in keys){q.Number(1,token);q.Step();q.Reset();}}
            long id;
            using(var d=new Statement(this,"INSERT INTO docs(path,bytes,ticks,kind,n,features) VALUES(?,?,?,?,?,?)")){
                d.String(1,path);d.Number(2,bytes);d.Number(3,ticks);d.String(4,kind);d.Number(5,image?64:features.Length);byte[] blob=new byte[features.Length*8];Buffer.BlockCopy(features,0,blob,0,blob.Length);d.Blob(6,blob);d.Step();id=sqlite3_last_insert_rowid(db);
            }
            using(var candidates=new Statement(this,"SELECT d.id,d.features FROM querytokens q CROSS JOIN postings p ON p.token=q.token CROSS JOIN docs d ON d.id=p.doc WHERE d.kind=? AND d.n>=? AND d.n<=? GROUP BY d.id"))
            using(var pair=new Statement(this,"INSERT INTO pairs(a,b,score) VALUES(?,?,?)")){
                candidates.String(1,kind);candidates.Number(2,image?64:(long)Math.Ceiling(features.Length*0.8));candidates.Number(3,image?64:(long)Math.Floor(features.Length/0.8));
                while(candidates.Step()==100){
                    if(cancel!=null && cancel())throw new OperationCanceledException();
                    long[] other=Decode(candidates.Handle,1);double score;
                    if(image){ulong xor=unchecked((ulong)features[0])^unchecked((ulong)other[0]);int distance=0;while(xor!=0 && distance<=6){xor&=xor-1;distance++;}if(distance>6)continue;score=1-distance/64.0;}
                    else{score=Jaccard(features,other);if(score+1e-12<0.8)continue;}
                    pair.Number(1,sqlite3_column_int64(candidates.Handle,0));pair.Number(2,id);pair.Real(3,score);pair.Step();pair.Reset();added++;
                }
            }
            using(var index=new Statement(this,"INSERT INTO postings(token,doc) VALUES(?,?)")){foreach(long token in keys){index.Number(1,token);index.Number(2,id);index.Step();index.Reset();}}
            Exec("COMMIT");committed=true;PairCount+=added;DocumentCount++;
        }finally{cancel=null;progressError=null;if(!committed){try{Exec("ROLLBACK");}catch{}}}
    }
    public sealed class Document {public string Path;public long Bytes,Ticks;}
    public sealed class Match {public long Id;public double Score;public Document Left,Right;}
    public Match[] Page(long offset,int count){
        var results=new System.Collections.Generic.List<Match>();
        using(var s=new Statement(this,"SELECT p.id,p.score,a.path,a.bytes,a.ticks,b.path,b.bytes,b.ticks FROM pairs p JOIN docs a ON a.id=p.a JOIN docs b ON b.id=p.b ORDER BY p.id LIMIT ? OFFSET ?")){
            s.Number(1,count);s.Number(2,offset);while(s.Step()==100)results.Add(new Match{Id=sqlite3_column_int64(s.Handle,0),Score=sqlite3_column_double(s.Handle,1),Left=new Document{Path=Text(s.Handle,2),Bytes=sqlite3_column_int64(s.Handle,3),Ticks=sqlite3_column_int64(s.Handle,4)},Right=new Document{Path=Text(s.Handle,5),Bytes=sqlite3_column_int64(s.Handle,6),Ticks=sqlite3_column_int64(s.Handle,7)}});
        }return results.ToArray();
    }
    public void RemoveMoved(string path){
        Exec("BEGIN IMMEDIATE");
        long removed=0;
        try {
            using(var s=new Statement(this,"DELETE FROM pairs WHERE a IN (SELECT id FROM docs WHERE path=?) OR b IN (SELECT id FROM docs WHERE path=?)")){s.String(1,path);s.String(2,path);s.Step();removed=sqlite3_changes(db);}
            using(var s=new Statement(this,"DELETE FROM postings WHERE doc IN (SELECT id FROM docs WHERE path=?)")){s.String(1,path);s.Step();}
            using(var s=new Statement(this,"DELETE FROM docs WHERE path=?")){s.String(1,path);s.Step();}
            Exec("COMMIT");PairCount-=removed;
        }catch{try{Exec("ROLLBACK");}catch{}throw;}
    }
    public void Dispose(){cancel=null;if(db!=IntPtr.Zero){sqlite3_close_v2(db);db=IntPtr.Zero;}if(WorkPath!=null){foreach(string suffix in new[]{"","-journal","-wal","-shm"}){string f=WorkPath+suffix;if(File.Exists(f))File.Delete(f);}}GC.KeepAlive(progress);}
}

public sealed class DiffLine {
    public string Kind;
    public int LeftNo;
    public int RightNo;
    public string Text;
}
public sealed class DiffSummary {
    public int Added;
    public int Removed;
    public int Equal;
    public double SimilarityPercent;
    public DiffLine[] Lines;
}
public static class OfflineTextDiff {
    static string[] SplitLines(string text) {
        if (string.IsNullOrEmpty(text)) return new string[0];
        var raw = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
        var list = new System.Collections.Generic.List<string>(raw.Length);
        for (int i = 0; i < raw.Length; i++) {
            var line = raw[i].Trim();
            if (line.Length > 0) list.Add(line);
        }
        return list.ToArray();
    }
    public static DiffSummary Compute(string leftText, string rightText) {
        var a = SplitLines(leftText);
        var b = SplitLines(rightText);
        int n = a.Length, m = b.Length;
        int maxLines = 600;
        if (n > maxLines) { var t = new string[maxLines]; Array.Copy(a, t, maxLines); a = t; n = maxLines; }
        if (m > maxLines) { var t = new string[maxLines]; Array.Copy(b, t, maxLines); b = t; m = maxLines; }

        int[,] dp = new int[n + 1, m + 1];
        for (int i = n - 1; i >= 0; i--) {
            for (int j = m - 1; j >= 0; j--) {
                if (string.Equals(a[i], b[j], StringComparison.Ordinal)) dp[i, j] = dp[i + 1, j + 1] + 1;
                else dp[i, j] = dp[i + 1, j] >= dp[i, j + 1] ? dp[i + 1, j] : dp[i, j + 1];
            }
        }
        var outLines = new System.Collections.Generic.List<DiffLine>(n + m);
        int x = 0, y = 0, added = 0, removed = 0, equal = 0;
        while (x < n && y < m) {
            if (string.Equals(a[x], b[y], StringComparison.Ordinal)) {
                outLines.Add(new DiffLine { Kind = "=", LeftNo = x + 1, RightNo = y + 1, Text = a[x] });
                equal++; x++; y++;
            } else if (dp[x + 1, y] >= dp[x, y + 1]) {
                outLines.Add(new DiffLine { Kind = "-", LeftNo = x + 1, RightNo = 0, Text = a[x] });
                removed++; x++;
            } else {
                outLines.Add(new DiffLine { Kind = "+", LeftNo = 0, RightNo = y + 1, Text = b[y] });
                added++; y++;
            }
        }
        while (x < n) { outLines.Add(new DiffLine { Kind = "-", LeftNo = x + 1, RightNo = 0, Text = a[x] }); removed++; x++; }
        while (y < m) { outLines.Add(new DiffLine { Kind = "+", LeftNo = 0, RightNo = y + 1, Text = b[y] }); added++; y++; }
        int total = equal + added + removed;
        double sim = total == 0 ? 100.0 : Math.Round((2.0 * equal) / (double)(n + m) * 100.0, 1);
        return new DiffSummary { Added = added, Removed = removed, Equal = equal, SimilarityPercent = sim, Lines = outLines.ToArray() };
    }
}
'@
function Invoke-EmbeddedPdfWorker {
$ErrorActionPreference="Stop"
function Read-OnePdf([string]$path) {
    try {
        $text=[OfflineDocumentText]::ReadFilter($path)
        if (-not $text -or $text.Trim().Length -lt 30) { throw '읽을 수 있는 본문이 없습니다. 사진으로 저장된 문서인지 확인해 주세요. (OCR 미지원)' }
        return @{Success=$true;Text=$text;Reason=''}
    } catch { return @{Success=$false;Text='';Reason=$_.Exception.Message} }
}

    [Console]::InputEncoding=[Text.UTF8Encoding]::new($false)
    [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
    try {
        Add-Type -TypeDefinition $script:NativeTextSource -ErrorAction Stop
        [Console]::Out.WriteLine((@{Ready=$true;Pid=$PID} | ConvertTo-Json -Compress)); [Console]::Out.Flush()
    } catch {
        [Console]::Out.WriteLine((@{Ready=$false;Reason=$_.Exception.Message} | ConvertTo-Json -Compress)); [Console]::Out.Flush(); exit 1
    }
    while ($null -ne ($line=[Console]::ReadLine())) {
        try { $request=$line | ConvertFrom-Json; $record=Read-OnePdf ([string]$request.Path) }
        catch { $record=@{Success=$false;Text='';Reason=$_.Exception.Message} }
        [Console]::Out.WriteLine(($record | ConvertTo-Json -Compress)); [Console]::Out.Flush()
    }
}
if($RunPdfWorker) { Invoke-EmbeddedPdfWorker; return }

$script:AppVersion='2.4'
# =====================================================================
#  파일 정리 도우미 - 공공기관 오프라인판
#  - 인터넷 연결 없이 동작 (Windows 기본 PowerShell + .NET 만 사용)
#  - 버튼을 누르면 조건에 맞는 파일을 찾아 목록으로 보여주고,
#    체크한 항목만 이동 / 휴지통 / 정리합니다.
#  - 삭제 대신 '_삭제예정' 폴더로 옮기고, 모든 이동은 '_정리기록'에
#    남기므로 [마지막 작업 되돌리기]로 복구할 수 있습니다.
# =====================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------------
#  오류 처리: 오류가 나도 프로그램이 꺼지지 않고, 원인을 기록 파일에 남김
# ---------------------------------------------------------------------
$script:ErrLog = Join-Path $PSScriptRoot '오류기록.txt'
function Write-ErrLog([string]$where, [string]$detail) {
    try {
        $text = "[{0}] {1}`r`n{2}`r`n`r`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $where, $detail
        [IO.File]::AppendAllText($script:ErrLog, $text, [Text.Encoding]::UTF8)
    } catch {
        try {
            $fallback=Join-Path ([IO.Path]::GetTempPath()) '파일정리도우미_오류기록.txt'
            [IO.File]::AppendAllText($fallback,$text,[Text.Encoding]::UTF8)
            $script:ErrLog=$fallback
        } catch { $script:LoggingUnavailable=$true }
    }
}
try { [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException) } catch { }
[System.Windows.Forms.Application]::add_ThreadException({
    param($s, $e)
    Write-ErrLog '처리되지 않은 오류' $e.Exception.ToString()
    try {
        [void][System.Windows.Forms.MessageBox]::Show(("예상하지 못한 오류가 났지만 프로그램은 계속 쓸 수 있습니다.`n`n{0}`n`n오류 기록: {1}" -f $e.Exception.Message, $script:ErrLog), '파일 정리 도우미', 'OK', 'Warning')
    } catch { }
})

# ---------------------------------------------------------------------
#  휴지통 보내기: 탐색기 확인/오류 창(계속(C) 등)을 띄우지 않는 방식
# ---------------------------------------------------------------------
$script:SilentBin = $false # 공공기관판에서는 직접 삭제 기능을 사용하지 않습니다.

# 지울 수 있는 파일인지 미리 확인 (사용 중·읽기 전용·권한 없음이면 건너뜀)
function Get-LockReason([string]$path) {
    if ([IO.Directory]::Exists($path)) { return $null }
    try {
        $fi = New-Object IO.FileInfo $path
        # 읽기 전용 파일도 옮기기는 가능하므로, '다른 곳에서 열려 있는지'만 확인
        if ($fi.IsReadOnly) { $access = 'Read' } else { $access = 'ReadWrite' }
        $fs = [IO.File]::Open($path, 'Open', $access, 'None')
        $fs.Dispose()
        return $null
    } catch [UnauthorizedAccessException] { return '접근 권한 없음' }
    catch [IO.IOException] { return '다른 프로그램에서 사용 중' }
    catch { return $_.Exception.Message }
}

# ---------------------------------------------------------------------
#  설정
# ---------------------------------------------------------------------
$script:TrashName = '_삭제예정'
$script:LogName   = '_정리기록'
$script:SkipNames = @($script:TrashName, $script:LogName, '$RECYCLE.BIN', 'System Volume Information', 'AppData')
$script:Protected = @($env:windir, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData) | Where-Object { $_ }

$script:Cache    = $null
$script:Cancel   = $false
$script:Suspend  = $false
$script:SelCount = 0
$script:SelMB    = 0.0

$ImageExt = @('.jpg','.jpeg','.png','.gif','.bmp','.tif','.tiff','.heic','.webp','.raw','.cr2','.nef','.arw','.dng')

$DocTypes = [ordered]@{
    '한글'       = @('.hwp','.hwpx')
    '워드'       = @('.doc','.docx','.rtf')
    '엑셀'       = @('.xls','.xlsx','.xlsm','.csv')
    '파워포인트' = @('.ppt','.pptx')
    'PDF'        = @('.pdf')
    '텍스트'     = @('.txt')
}
$ExtToDocType = @{}
foreach ($k in $DocTypes.Keys) { foreach ($e in $DocTypes[$k]) { $ExtToDocType[$e] = $k } }

# ---------------------------------------------------------------------
#  안전 규칙: 일반 사용자 파일만 다룸
#  - 아래 확장자(문서·사진·동영상·음악·압축)가 아닌 파일은 목록에 아예 나오지 않음
#  - 프로그램/드라이버 파일(.dll .sys .inf .cat 등)이 들어 있는 폴더는
#    그 아래 전체를 통째로 건너뜀 (프로그램 안의 그림 파일 등을 건드리지 않도록)
# ---------------------------------------------------------------------
$UserExt = @(
    # 문서
    '.hwp','.hwpx','.doc','.docx','.rtf','.odt','.xls','.xlsx','.xlsm','.csv','.ods',
    '.ppt','.pptx','.odp','.pdf','.txt',
    # 사진
    '.jpg','.jpeg','.png','.gif','.bmp','.tif','.tiff','.heic','.webp','.raw','.cr2','.nef','.arw','.dng',
    # 동영상
    '.mp4','.avi','.mov','.wmv','.mkv','.m4v','.mts',
    # 음악·녹음
    '.mp3','.wav','.m4a','.wma','.flac',
    # 압축
    '.zip','.7z','.rar','.alz','.egg'
)
$ProgramMarkExt = @('.dll','.sys','.inf','.cat','.ocx','.drv','.cpl','.mui')

# 중복 파일 중 '남길 파일'을 고를 때, 이런 폴더에 있는 것은 사본일 가능성이 높다고 봄
$TempishDirs = @('다운로드','Downloads','바탕 화면','바탕화면','Desktop','카카오톡 받은 파일','KakaoTalk Downloads',
                 '받은 파일','임시','temp','tmp','백업','backup','새 폴더','New folder')
$script:SkipNames += @('.git', 'node_modules', 'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData',
                       'Recovery', 'PerfLogs', 'Boot', 'Config.Msi', 'MSOCache', 'Intel', 'AMD', 'NVIDIA', 'Drivers', 'OneDriveTemp')

# 쓰레기 파일 규칙: 문서 프로그램·윈도우 탐색기가 남기는 것만 (패턴, 설명, 기본 체크 여부)
$JunkRules = @(
    @('~$*',         '문서 편집 중 생긴 임시 잠금 파일', $true),
    @('*.asv',       '한글 자동 저장 파일',              $true),
    @('Thumbs.db',   '윈도우 사진 미리보기 캐시',        $true),
    @('ehthumbs.db', '윈도우 사진 미리보기 캐시',        $true),
    @('.DS_Store',   '맥에서 복사할 때 생긴 파일',       $true),
    @('._*',         '맥에서 복사할 때 생긴 파일',       $true)
)

# "보고서 - 복사본", "보고서 (2)", "사진_copy" 같은 이름
#  괄호 숫자는 1~2자리만 사본 번호로 봄 → '계획서(2024)', '회의록 (2023)' 같은 연도는 제외
$CopyRegex = '^(?<base>.+?)(?:\s*-\s*(?:복사본|사본|copy)(?:\s*\([1-9]\d?\))?|\s+(?:복사본|사본)|_(?:copy|복사본|사본)|\s*\([1-9]\d?\))$'

# ---------------------------------------------------------------------
#  공통 도우미
# ---------------------------------------------------------------------
function Show-ModalDialog($dlg) {
    if ($script:form -and ($script:form -is [System.Windows.Forms.IWin32Window])) { return $dlg.ShowDialog($script:form) }
    return $dlg.ShowDialog()
}

function Show-Msg([string]$text, [string]$icon = 'Information') {
    [void][System.Windows.Forms.MessageBox]::Show($form, $text, '파일 정리 도우미', 'OK', $icon)
}

function Confirm-Msg([string]$text) {
    $r = [System.Windows.Forms.MessageBox]::Show($form, $text, '파일 정리 도우미', 'YesNo', 'Question')
    return ($r -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Set-Status([string]$text) {
    if ($statusLabel) { $statusLabel.Text = $text }
    [System.Windows.Forms.Application]::DoEvents()
}


function Update-Count {
    $k = 0; $mb = 0.0
    $selectedPaths=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $table.Rows) {
        if ($r['선택'] -and $selectedPaths.Add([string]$r['전체경로'])) { $k++; $mb += [double]$r['크기(MB)'] }
    }
    $script:SelCount = $k; $script:SelMB = $mb
    Show-Count
}

function Set-Busy([bool]$b) {
    $script:Busy = $b
    foreach ($btn in $script:LockButtons) { $btn.Enabled = -not $b }
    Update-SimilarityPager
    $grid.ReadOnly = $b
    $txtRoot.ReadOnly = $b
    $btnStop.Enabled = $b
    if ($b) { $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor; $script:Cancel = $false }
    else    { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
    if($btnExKeep -and -not $b) { $btnExKeep.Enabled=Test-BulkSelectionSafe }
}

function Get-Root {
    $r = $txtRoot.Text.Trim().Trim('"')
    if ($r -match '^[A-Za-z]:\\?$') { $r = $r.Substring(0, 2) + '\' } else { $r = $r.TrimEnd('\') }
    if (-not $r -or -not [IO.Directory]::Exists($r)) {
        Show-Msg '정리할 폴더를 먼저 선택해 주세요. (폴더가 없거나 경로가 잘못되었습니다)' 'Warning'
        return $null
    }
    return (New-Object IO.DirectoryInfo $r).FullName
}

function Open-InExplorer([string]$path) {
    if ($path -and [IO.Directory]::Exists($path)) { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $path) }
}

function Test-PathAny([string]$p) { return ([IO.File]::Exists($p) -or [IO.Directory]::Exists($p)) }

function Get-UniquePath([string]$path) {
    if (-not (Test-PathAny $path)) { return $path }
    $dir  = [IO.Path]::GetDirectoryName($path)
    $base = [IO.Path]::GetFileNameWithoutExtension($path)
    $ext  = [IO.Path]::GetExtension($path)
    $i = 2
    while ($true) {
        $p = Join-Path $dir ('{0} ({1}){2}' -f $base, $i, $ext)
        if (-not (Test-PathAny $p)) { return $p }
        $i++
    }
}



function Get-TakenDate($f) {
    if (@('.jpg','.jpeg','.tif','.tiff') -notcontains $f.Extension) { return $null }
    $fs = $null; $img = $null
    try {
        $fs  = [IO.File]::OpenRead($f.FullName)
        $img = [System.Drawing.Image]::FromStream($fs, $false, $false)
        foreach ($id in 36867, 306) {   # 촬영 일시, 이미지 일시
            if ($img.PropertyIdList -contains $id) {
                $s = [Text.Encoding]::ASCII.GetString($img.GetPropertyItem($id).Value).Trim([char]0).Trim()
                $d = [datetime]::MinValue
                if ([datetime]::TryParseExact($s, 'yyyy:MM:dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$d)) {
                    return $d
                }
            }
        }
    } catch { }
    finally {
        if ($img) { $img.Dispose() }
        if ($fs)  { $fs.Dispose() }
    }
    return $null
}

# ---------------------------------------------------------------------
#  폴더 전체 읽기 (한 번 읽으면 기억해 두고 재사용)
# ---------------------------------------------------------------------
function Get-SingleRootScan([string]$root) {
    if ($script:Protected | Where-Object { $root.TrimEnd('\').Equals($_.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase) -or $root.StartsWith($_.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase) }) { throw '시스템 보호 폴더는 검사할 수 없습니다.' }
    if (([IO.File]::GetAttributes($root)) -band [IO.FileAttributes]::ReparsePoint) { throw '연결 폴더는 검사할 수 없습니다.' }
    foreach ($part in $root.Split('\')) { if ($script:SkipNames -contains $part) { throw '제외 폴더는 검사할 수 없습니다.' } }
    $script:Cache = $null # 매 검사마다 최신 상태 재열거
    if ($script:Cache -and $script:Cache.Root -eq $root) { return $script:Cache }

    $files    = New-Object 'System.Collections.Generic.List[System.IO.FileInfo]'   # 일반 사용자 파일
    $junk     = New-Object 'System.Collections.Generic.List[System.IO.FileInfo]'   # 쓰레기 규칙에 맞는 파일
    $dirs     = New-Object 'System.Collections.Generic.List[System.IO.DirectoryInfo]'
    $nonEmpty = New-Object 'System.Collections.Generic.List[string]'  # 무엇이든 들어 있어서 '빈 폴더'가 아닌 곳
    $progDirs = New-Object 'System.Collections.Generic.List[string]'  # 프로그램/드라이버 폴더라 건너뛴 곳
    $failed   = New-Object 'System.Collections.Generic.List[string]'
    $stack    = New-Object 'System.Collections.Generic.Stack[System.IO.DirectoryInfo]'
    $stack.Push((New-Object IO.DirectoryInfo $root))
    $n = 0

    while ($stack.Count -gt 0) {
        if ($script:Cancel) { return $null }
        $d = $stack.Pop()
        try { $all = $d.GetFiles() }
        catch { $failed.Add($d.FullName); $nonEmpty.Add($d.FullName); continue }

        if ($all.Count -gt 0) { $nonEmpty.Add($d.FullName) }

        # 프로그램/드라이버 파일이 하나라도 있으면 이 폴더와 그 아래는 건드리지 않음
        #  - 선택한 폴더 자체에는 적용하지 않음 (C:\ 맨 위의 pagefile.sys 같은 윈도우 숨김 파일 때문에 전체가 막히지 않도록)
        #  - 숨김·시스템 속성 파일은 판단에서 제외
        $isProgram = $false
        if ($d.FullName.TrimEnd('\') -ne $root.TrimEnd('\') -or $root.TrimEnd('\').Length -gt 2) {
            foreach ($f in $all) {
                if ($f.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)) { continue }
                if ($ProgramMarkExt -contains $f.Extension) { $isProgram = $true; break }
            }
        }
        if ($isProgram) { if($d.FullName.TrimEnd('\') -eq $root.TrimEnd('\')) { throw '선택한 폴더에 프로그램·드라이버 파일이 있어 검사하지 않았습니다. 문서가 들어 있는 하위 폴더를 직접 선택해 주세요.' }; $progDirs.Add($d.FullName); $nonEmpty.Add($d.FullName); continue }

        foreach ($f in $all) {
            Pulse ('폴더 읽는 중: '+$d.FullName)
            if ($f.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::System)) { continue }
            if ($UserExt -contains $f.Extension) { $files.Add($f); continue }
            foreach ($rule in $JunkRules) { if ($f.Name -like $rule[0]) { $junk.Add($f); break } }
        }

        try { $subs = $d.GetDirectories() } catch { $subs = @(); $failed.Add($d.FullName); $nonEmpty.Add($d.FullName) }
        foreach ($s in $subs) {
            # '문서명_files' 같은 폴더는 저장한 웹페이지·HTML 문서에 딸린 그림 폴더이므로 건드리지 않음
            $skip = ($script:SkipNames -contains $s.Name) -or ($script:Protected -contains $s.FullName) -or
                    ($s.Name -match '(?i)(_files|\.files|_파일|\.fld)$') -or
                    ($s.Name.StartsWith('$')) -or
                    ($s.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::System))
            if ($skip) { $nonEmpty.Add($d.FullName); continue }   # 건너뛴 폴더를 품은 상위 폴더는 빈 폴더로 보지 않음
            $dirs.Add($s)
            $stack.Push($s)
        }
        $n++
        if ($n % 100 -eq 0) { Set-Status ('폴더 읽는 중...  폴더 {0:N0}개 / 대상 파일 {1:N0}개' -f $n, $files.Count) }
    }
    $script:Cache = @{ Root = $root; Files = $files; Junk = $junk; Dirs = $dirs; NonEmpty = $nonEmpty; ProgDirs = $progDirs; Failed = $failed }
    return $script:Cache
}

# ---------------------------------------------------------------------
#  목록(표) 관련
# ---------------------------------------------------------------------
$table = New-Object System.Data.DataTable
[void]$table.Columns.Add('선택',        [bool])
[void]$table.Columns.Add('그룹',        [string])
[void]$table.Columns.Add('이름',        [string])
[void]$table.Columns.Add('폴더',        [string])
[void]$table.Columns.Add('크기(MB)',    [double])
[void]$table.Columns.Add('크기(바이트)', [long])
[void]$table.Columns.Add('수정일',      [datetime])
[void]$table.Columns.Add('비고',        [string])
[void]$table.Columns.Add('이동할 위치', [string])
[void]$table.Columns.Add('전체경로',    [string])

# 일괄 정리 중 상태
$script:InBatch = $false
$script:VersionAutoCheck = $false
$script:KeepSet = $null      # 어느 기준에서든 '남김'으로 정해진 파일 (절대 옮기지 않음)
$script:RowByPath = $null    # 이미 목록에 들어간 파일 (같은 파일 두 번 넣지 않음)
$script:BatchMsgs = $null

function Add-Row([bool]$chk, [string]$grp, $item, [string]$note, [string]$dest) {
    if (Test-ComparisonOnly $item.FullName) { $note='남김 - 비교용 폴더에 있는 파일이므로 그대로 둡니다.' }
    $chk = $note.StartsWith('추천 -') # 명시적 추천만 사전 선택
    if($chk -and $item -is [IO.FileInfo] -and $item.Length -eq 0) { $chk=$false; $note='직접 확인 - 내용이 없는 빈 파일은 자동으로 추천하지 않습니다.' }
    $full = $item.FullName
    if ($script:InBatch) {
        # 일괄 정리에서는 '옮길 것'만 목록에 넣고, '남김'은 보호 목록에 기억
        if ($note.StartsWith('남김')) {
            [void]$script:KeepSet.Add($full)
            if ($script:RowByPath.ContainsKey($full)) { $table.Rows.Remove($script:RowByPath[$full]); $script:RowByPath.Remove($full) }
            return
        }
        if (-not $chk) { return }
        if ($script:KeepSet.Contains($full) -or $script:RowByPath.ContainsKey($full)) { return }
    }
    if ($item -is [IO.FileInfo]) { $mb = [math]::Round($item.Length / 1MB, 2); $folder = $item.DirectoryName }
    else { $mb = 0.0; $folder = $item.Parent.FullName }
    if ($item -is [IO.FileInfo]) { $bytes = [long]$item.Length } else { $bytes = [long]0 }
    $row = $table.Rows.Add($chk, $grp, $item.Name, $folder, $mb, $bytes, $item.LastWriteTime, $note, $dest, $full)
    if ($script:InBatch) { $script:RowByPath[$full] = $row }
}

function Save-GridColumnWidths {
    if(-not $script:ColumnSizingReady) { return }
    if($null -eq $script:ColumnWidths) { $script:ColumnWidths=@{} }
    foreach($column in $grid.Columns) { $script:ColumnWidths[$column.Name]=$column.Width }
}
function Format-Grid {
    if ($grid.Columns.Count -eq 0) { return }
    if($null -eq $script:ColumnWidths) { $script:ColumnWidths=@{} }
    $script:FormattingColumns=$true
    try {
        $grid.AllowUserToResizeColumns=$true
        $grid.AutoSizeColumnsMode='None'
        $grid.ScrollBars='Both'
        $grid.ShowCellToolTips=$true
        $widths=@{'선택'=48;'그룹'=100;'이름'=220;'폴더'=260;'크기(MB)'=90;'크기(바이트)'=105;'수정일'=125;'비고'=280;'이동할 위치'=480;'전체경로'=300}
        foreach ($column in $grid.Columns) {
            $column.AutoSizeMode='None'; $column.Resizable='True'; $column.MinimumWidth=40
            $column.ReadOnly=($column.Name -ne '선택')
            $column.DefaultCellStyle.WrapMode='False'
            $width=120
            if($widths.ContainsKey($column.Name)) { $width=$widths[$column.Name] }
            if($script:ColumnWidths.ContainsKey($column.Name)) { $width=$script:ColumnWidths[$column.Name] }
            $column.Width=[math]::Max($column.MinimumWidth,$width)
        }
        $grid.Columns['전체경로'].Visible=$false
        $grid.Columns['크기(MB)'].DefaultCellStyle.Format='N2'
        $grid.Columns['크기(MB)'].DefaultCellStyle.Alignment='MiddleRight'
        $grid.Columns['크기(바이트)'].DefaultCellStyle.Format='N0'
        $grid.Columns['크기(바이트)'].DefaultCellStyle.Alignment='MiddleRight'
        $grid.Columns['수정일'].DefaultCellStyle.Format='yyyy-MM-dd HH:mm'
        Format-UXGrid
    } finally { $script:FormattingColumns=$false; $script:ColumnSizingReady=$true }
}
function Update-PathPreview {
    if(-not $script:PathPreview) { return }
    $script:PathPreview.Text=''
    $script:PathPreviewLabel.Text='현재 파일 위치'
    if(-not $grid.CurrentRow -or -not $grid.CurrentRow.DataBoundItem) { return }
    $row=$grid.CurrentRow.DataBoundItem.Row
    if($row.RowState -eq [Data.DataRowState]::Deleted) { return }
    $destination=[string]$row['이동할 위치']
    if($destination) {
        $script:PathPreviewLabel.Text='이동할 폴더'
        $script:PathPreview.Text=$destination
    } else { $script:PathPreview.Text=[string]$row['전체경로'] }
    $script:PathPreview.SelectionStart=0; $script:PathPreview.SelectionLength=0
}

function Start-Template([string]$title, [string]$desc) {
    $root = Get-Root
    if (-not $root) { return $null }
    Reset-SimilaritySession
    $script:DuplicateReadFailures=0
    $script:ActivePrimaryRoot=$root
    if ($script:InBatch) {
        Set-Status ("[일괄 정리] {0} 찾는 중..." -f $title)
    } else {
        if ($root.Length -le 3) {
            if (-not (Confirm-Msg "드라이브 전체($root)를 검사합니다.`n시간이 오래 걸릴 수 있습니다. (윈도우·프로그램 폴더는 자동으로 제외됩니다)`n`n계속할까요?")) { return $null }
        }
        Set-Busy $true
        $lblInfo.Text = "[$title]  $desc"
        Save-GridColumnWidths
        $script:ColumnSizingReady=$false
        $grid.DataSource = $null
        $table.Clear()
        $script:SelCount=0; $script:SelMB=0; Show-Count
        $table.BeginLoadData()
    }
    $scan = Get-Scan $root
    if (-not $scan) { End-Template '중지했습니다.'; return $null }
    return @{ Root = $root; Scan = $scan }
}

function End-Template([string]$msg) {
    if ($script:InBatch) { [void]$script:BatchMsgs.Add($msg); return }
    try { $table.EndLoadData() } catch { }
    $grid.DataSource = $table
    Format-Grid
    Set-Busy $false
    Update-Count
    if ($script:Cache -and $script:Cache.ProgDirs.Count -gt 0) {
        $msg += '   (프로그램·드라이버 폴더 {0}개는 보호를 위해 건너뜀)' -f $script:Cache.ProgDirs.Count
    }
    if ($script:Cache -and $script:Cache.Failed.Count -gt 0) {
        $msg += '   (권한이 없어 못 읽은 폴더 {0}개 건너뜀)' -f $script:Cache.Failed.Count
    }
    if($script:DuplicateReadFailures -gt 0) { $msg += ' | 중복 비교 읽기 실패 {0}개: 해당 파일은 남아 있습니다.' -f $script:DuplicateReadFailures }
    $lblInfo.Text += "`n"+$msg
    Set-Status $msg
}

# ---------------------------------------------------------------------
#  찾기 템플릿
# ---------------------------------------------------------------------
function Test-CopyLike($f) {
    return ([IO.Path]::GetFileNameWithoutExtension($f.Name) -match $CopyRegex)
}
function Test-TempishPlace($f) {
    foreach ($part in $f.DirectoryName.Split('\')) { if ($TempishDirs -contains $part) { return $true } }
    return $false
}
# 남길 파일이 맨 앞에 오도록 정렬
#  0 = 정리된 위치 우선: '복사본' 이름이 아니고, 다운로드·바탕화면·카톡 받은 파일 등이 아닌 곳에 있는 파일 우선
#  1 = 가장 오래된 파일, 2 = 가장 최근 파일, 3 = 경로가 가장 짧은 파일
function Sort-NaturalKeepFirst($files, [int]$mode) {
    switch ($mode) {
        1 { return ($files | Sort-Object LastWriteTime, { $_.FullName.Length }) }
        2 { return ($files | Sort-Object @{ Expression = 'LastWriteTime'; Descending = $true }, @{ Expression = { $_.FullName.Length } }) }
        3 { return ($files | Sort-Object { $_.FullName.Length }, LastWriteTime) }
        default {
            return ($files | Sort-Object { [int](Test-CopyLike $_) }, { [int](Test-TempishPlace $_) }, LastWriteTime, { $_.FullName.Length })
        }
    }
}
function Get-KeepReason($f, [int]$mode) {
    switch ($mode) {
        1 { return '가장 오래된 파일' }
        2 { return '가장 최근 파일' }
        3 { return '경로가 가장 짧은 파일' }
        default {
            if (-not (Test-CopyLike $f) -and -not (Test-TempishPlace $f)) { return '정리된 위치의 원본 이름 파일' }
            return '가장 오래된 파일'
        }
    }
}


function Find-CopyNames {
    $ctx = Start-Template '사본 이름' '"- 복사본", "(2)", "_copy" 같은 이름의 파일입니다. 원본과 내용이 똑같은 것만 체크해 둡니다.'
    if (-not $ctx) { return }
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $cnt = 0; $same = 0
    foreach ($f in $ctx.Scan.Files) {
        if ($script:Cancel) { break }
        $base = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        if (-not ($base -match $CopyRegex)) { continue }
        $origName = $Matches['base'] + $f.Extension
        $orig = Join-Path $f.DirectoryName $origName
        if (-not [IO.File]::Exists($orig)) { continue }
        $cnt++
        if ($cnt % 20 -eq 0) { Set-Status ('사본 확인 중... {0:N0}개' -f $cnt) }
        if ([IO.File]::Exists($orig)) {
            $o = New-Object IO.FileInfo $orig
            $h1 = $null; $h2 = $null
            if ($o.Length -eq $f.Length) { $h1 = Get-Hash $md5 $o.FullName; $h2 = Get-Hash $md5 $f.FullName }
            if ($h1 -and $h2 -and $h1 -eq $h2) {
                $script:References[$f.FullName] = $o.FullName
                Add-Row $true '사본 (내용 같음)' $f ("추천 - 원본 '{0}'과 내용 동일" -f $origName) ''; $same++
            } else {
                Add-Row $false '이름만 사본 (내용 다름)' $f ("'{0}'와 내용이 달라 수정본일 수 있음 - 직접 확인" -f $origName) ''
            }
        }
        # 같은 폴더에 원래 이름 파일이 없으면 이 파일이 유일본이므로 목록에 넣지 않음
    }
    $md5.Dispose()
    End-Template ('원본이 같은 폴더에 있는 사본 {0:N0}개 중 내용까지 같은 것 {1:N0}개 (체크됨)' -f $cnt, $same)
}

# 버전 표시: 끝에 붙은 v2, ver.3, rev1, 최종, 최최종, 진짜최종, final, 수정, 수정본, 초안, draft, 1차 등
$VersionRegex = '(?i)(?:[\s_\-\.]*\(\d{1,3}\)|[\s_\-\.]*[\(\[]?(?:v\d+(?:\.\d+)*|ver\.?\s*\d+(?:\.\d+)*|rev\.?\s*\d+|진짜\s*최+종(?:본|완성)?\s*\d*|최+종(?:본|완성)?\s*\d*|final\s*\d*|수정본?\s*\d*|검토본?\s*\d*|결재본?\s*\d*|보고용\s*\d*|제출용\s*\d*|완성본\s*\d*|복사본\s*\d*|사본\s*\d*|copy\s*\d*|초안|draft|\d+\s*차)[\)\]]?)$'

function Get-VersionBase([string]$base) {
    # 끝에 붙은 버전 표시를 반복해서 떼어냄 ('보고서_v2_최종' → '보고서')
    $b = $base
    while ($true) {
        $n = [regex]::Replace($b, $VersionRegex, '')
        if ($n -eq $b) { break }
        $b = $n
    }
    return $b.Trim()
}

function Find-Versions {
    $ctx = Start-Template '여러 버전 파일' "'v1, v2', '최종', '수정본', '1차' 처럼 버전 표시만 다른 파일을 묶습니다. 그룹마다 가장 최근 파일을 남김으로 표시하며, 자동 체크는 하지 않습니다. 확인 후 하단의 [남김(기준 파일) 외 모두 선택]을 누르세요."
    if (-not $ctx) { return }
    $groups = @{}
    $fi = 0; $ftot = $ctx.Scan.Files.Count
    foreach ($f in $ctx.Scan.Files) {
        $fi++
        if (($fi % 250) -eq 0) { Pulse ("버전 파일 분류 중 ({0:N0}/{1:N0})" -f $fi, $ftot) }
        $base = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $vb = Get-VersionBase $base
        if (-not $vb) { continue }
        $key = ($f.DirectoryName + '|' + $vb + '|' + $f.Extension).ToLower()
        if (-not $groups.ContainsKey($key)) { $groups[$key] = New-Object 'System.Collections.Generic.List[System.IO.FileInfo]' }
        $groups[$key].Add($f)
    }
    $gid = 0; $older = 0; $ki = 0; $ktot = $groups.Count
    foreach ($key in @($groups.Keys)) {
        $ki++
        if (($ki % 200) -eq 0) { Pulse ("버전 목록 정리 중 ({0:N0}/{1:N0})" -f $ki, $ktot) }
        $g = $groups[$key]
        if ($g.Count -lt 2) { continue }
        $sorted = @($g | Sort-Object @{ Expression = 'LastWriteTime'; Descending = $true })
        $gid++
        $label = '버전 #{0} ({1}개)' -f $gid, $sorted.Count
        for ($i = 0; $i -lt $sorted.Count; $i++) {
            if ($i -eq 0) { Add-Row $false $label $sorted[$i] '남김 - 가장 최근에 수정한 버전' '' }
            else { Add-Row ([bool]$script:VersionAutoCheck) $label $sorted[$i] ('예전 버전 ({0:yyyy-MM-dd} 수정)' -f $sorted[$i].LastWriteTime) ''; $older++ }
        }
    }
    End-Template ('버전 그룹 {0:N0}개, 예전 버전 {1:N0}개. 확인 후 하단의 [남김(기준 파일) 외 모두 선택]을 누르세요.' -f $gid, $older)
}



function Find-Large {
    $limitMB = [int]$numLarge.Value
    $ctx = Start-Template '큰 파일' ("{0}MB 이상인 파일을 큰 순서대로 보여줍니다. (자동 체크 안 함)" -f $limitMB)
    if (-not $ctx) { return }
    $limit = [long]$limitMB * 1MB
    $list = @($ctx.Scan.Files | Where-Object { $_.Length -ge $limit } | Sort-Object Length -Descending)
    foreach ($f in $list) { Add-Row $false '큰 파일' $f '' '' }
    End-Template ('{0}MB 이상 파일 {1:N0}개' -f $limitMB, $list.Count)
}

function Find-Old {
    $years = [int]$numOld.Value
    $ctx = Start-Template '오래된 파일' ("{0}년 넘게 수정되지 않은 파일을 오래된 순서로 보여줍니다. (자동 체크 안 함)" -f $years)
    if (-not $ctx) { return }
    $cut = (Get-Date).AddYears(-$years)
    $list = @($ctx.Scan.Files | Where-Object { $_.LastWriteTime -lt $cut } | Sort-Object LastWriteTime)
    foreach ($f in $list) { Add-Row $false '오래된 파일' $f '' '' }
    End-Template ('{0}년 이상 지난 파일 {1:N0}개' -f $years, $list.Count)
}

function Find-OldDays([int]$days = 30) {
    $ctx = Start-Template ('오래된 파일 ({0}일+)' -f $days) ('{0}일 넘게 수정되지 않은 파일을 오래된 순서로 보여줍니다. 다운로드 폴더 정리에 유용합니다. (자동 체크 안 함)' -f $days)
    if (-not $ctx) { return }
    $cut = (Get-Date).AddDays(-$days)
    $list = @($ctx.Scan.Files | Where-Object { $_.LastWriteTime -lt $cut } | Sort-Object LastWriteTime)
    foreach ($f in $list) { Add-Row $false ('{0}일 이상' -f $days) $f ('{0:yyyy-MM-dd} 수정' -f $f.LastWriteTime) '' }
    End-Template ('{0}일 이상 지난 파일 {1:N0}개' -f $days, $list.Count)
}


function Plan-Photos {
    $ctx = Start-Template '사진 날짜별 정리' "사진을 '사진정리\연도\연도-월' 폴더로 옮길 계획입니다. 촬영일 정보가 없으면 수정일을 씁니다. [정리 실행]을 눌러야 실제로 옮깁니다."
    if (-not $ctx) { return }
    $destRoot = Join-Path $ctx.Root '사진정리'
    $prefix = $destRoot + '\'
    $n = 0
    foreach ($f in $ctx.Scan.Files) {
        if ($script:Cancel) { break }
        if ($ImageExt -notcontains $f.Extension) { continue }
        if ($f.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $n++
        if ($n % 25 -eq 0) { Set-Status ('사진 날짜 읽는 중... {0:N0}장' -f $n) }
        $dt = Get-TakenDate $f
        $src = '촬영일'
        if (-not $dt) { $dt = $f.LastWriteTime; $src = '수정일' }
        $dest = Join-Path $destRoot ('{0:yyyy}\{0:yyyy-MM}' -f $dt)
        Add-Row $true '사진' $f ('이동 예정 -> 사진정리\{0:yyyy}\{0:yyyy-MM} ({1})' -f $dt, $src) $dest
    }
    End-Template ('정리할 사진 {0:N0}장. 확인 후 [분류 이동 실행]을 누르세요.' -f $table.Rows.Count)
}

function Plan-Docs {
    $ctx = Start-Template '문서 종류별 정리' "문서를 '문서정리\종류\연도' 폴더로 옮길 목록입니다. 확인 후 [분류 이동 실행]을 누르면 실제로 이동합니다."
    if (-not $ctx) { return }
    $destRoot = Join-Path $ctx.Root '문서정리'
    $prefix = $destRoot + '\'
    foreach ($f in $ctx.Scan.Files) {
        $ext = $f.Extension.ToLower()
        if (-not $ExtToDocType.ContainsKey($ext)) { continue }
        if ($f.Name -like '~$*') { continue }
        if ($f.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $type = $ExtToDocType[$ext]
        $dest = Join-Path $destRoot ('{0}\{1:yyyy}' -f $type, $f.LastWriteTime)
        Add-Row $true $type $f ('이동 예정 -> 문서정리\{0}\{1:yyyy}' -f $type, $f.LastWriteTime) $dest
    }
    End-Template ('정리할 문서 {0:N0}개. 확인 후 [분류 이동 실행]을 누르세요.' -f $table.Rows.Count)
}

# ---------------------------------------------------------------------
#  일괄 정리
# ---------------------------------------------------------------------


# ---------------------------------------------------------------------
#  실행 동작
# ---------------------------------------------------------------------
function Get-CheckedRows {
    if ($grid) { [void]$grid.EndEdit() }
    $list = New-Object System.Collections.ArrayList
    $selectedPaths=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $table.Rows) { if ($r['선택'] -and $selectedPaths.Add([string]$r['전체경로'])) { [void]$list.Add($r) } }
    return ,$list
}

function Save-Log([string]$root, [string]$actionName, $log) {
    if ($log.Count -eq 0) { return }
    $dir = Join-Path $root $script:LogName
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $safe = $actionName -replace '[\\/:*?"<>|\s]', ''
    $file = Join-Path $dir ('{0}_{1}.csv' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $safe)
    $log | Export-Csv -LiteralPath $file -NoTypeInformation -Encoding UTF8
}

function Finish-Action($done, $errs, [string]$actionName) {
    $script:Suspend = $true
    $indexFailed=$false
    foreach ($r in $done) {
        if($script:SimilaritySession) {
            try { $script:SimilaritySession.Store.RemoveMoved([string]$r['전체경로']) }
            catch { Write-ErrLog '이동 후 후보 갱신' $_.Exception.Message; Reset-SimilaritySession; $indexFailed=$true }
        }
        $table.Rows.Remove($r)
    }
    $script:Suspend = $false
    $script:Cache = $null
    Set-Busy $false
    Update-Count
    if($indexFailed) { $table.Clear(); Update-Count }
    if($script:SimilaritySession) { Show-SimilarityPage $script:SimilaritySession.Page }
    $state='선택 항목 처리 결과'; if($script:Cancel) { $state='작업 중지 · 현재까지 처리 결과' }
    $msg = '{0}: {1} {2:N0}개 처리. 전체 파일 청소 완료를 뜻하지 않습니다.' -f $state,$actionName,$done.Count
    $msg += "`n남은 화면 항목 {0:N0}개. 기준 파일과 수동 검토 항목은 남겨 둡니다." -f $table.Rows.Count
    if($script:SimilaritySession) { $lblInfo.Text=(Get-SimilaritySummary)+"`n"+$script:SimilaritySession.Description; $msg += "`n"+(Get-SimilaritySummary) }
    $msg += "`n_삭제예정 폴더로 옮기는 것만으로 디스크 여유 공간은 늘지 않습니다. [삭제예정 관리]에서 확인하세요."
    if($indexFailed) { $msg += "`n이동은 처리했으나 후보 목록 갱신에 실패했습니다. 목록을 비웠으니 다시 검사해 주세요." }
    if ($errs.Count -gt 0) {
        $errFile = Join-Path $env:TEMP ('파일정리_실패목록_{0}.txt' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $errs | Set-Content -LiteralPath $errFile -Encoding UTF8
        $msg += "`n`n실패 {0:N0}개 (예: {1})`n`n실패 목록 파일: {2}" -f $errs.Count, $errs[0], $errFile
    }
    Set-Status ($msg -split "`n")[0]
    Show-Msg $msg
}


function Action-ToTrashFolder {
    $root = Get-Root; if (-not $root) { return }
    $rows = Get-CheckedRows
    if ($rows.Count -eq 0) { Show-Msg '체크된 항목이 없습니다.'; return }
    $trashRoot = Join-Path (Join-Path $root $script:TrashName) (Get-Date -Format 'yyyyMMdd_HHmmss')
    $q = "체크한 {0:N0}개 항목({1:N1} MB)을 아래 폴더로 옮깁니다.`n`n{2}`n`n원래 폴더 구조 그대로 옮기므로 [마지막 작업 되돌리기]로 복구할 수 있습니다.`n며칠 써 보고 문제가 없으면 이 폴더를 직접 지우세요.`n`n진행할까요?" -f $rows.Count, $script:SelMB, $trashRoot
    if (-not (Confirm-Msg $q)) { return }
    $rootSlash = $root.TrimEnd('\') + '\'
    Invoke-MoveRows $rows {
        param($r)
        $p = [string]$r['전체경로']
        if ($p.StartsWith($rootSlash, [StringComparison]::OrdinalIgnoreCase)) { $rel = $p.Substring($rootSlash.Length) }
        else { $rel = [IO.Path]::GetFileName($p) }
        Join-Path $trashRoot $rel
    } '삭제예정 폴더로 이동' $root $trashRoot
}

function Action-Organize {
    $root = Get-Root; if (-not $root) { return }
    $rows = New-Object System.Collections.ArrayList
    foreach ($r in (Get-CheckedRows)) { if ([string]$r['이동할 위치']) { [void]$rows.Add($r) } }
    if ($rows.Count -eq 0) {
        Show-Msg "[정리 실행]은 [사진 날짜별 정리] 또는 [문서 종류별 정리]로 찾은 목록에서 사용합니다.`n('이동할 위치'가 있는 체크 항목이 없습니다)"
        return
    }
    $q = "체크한 {0:N0}개 파일을 '이동할 위치' 열에 적힌 폴더로 옮깁니다.`n이름이 겹치면 뒤에 (2), (3)을 붙입니다.`n`n진행할까요?" -f $rows.Count
    if (-not (Confirm-Msg $q)) { return }
    # 열어 줄 폴더: 정리 폴더의 맨 위 (예: ...\사진정리)
    $openPath = [string]$rows[0]['이동할 위치']
    $rootT = $root.TrimEnd('\')
    while ($openPath -and ([IO.Path]::GetDirectoryName($openPath)).TrimEnd('\') -ne $rootT) {
        $openPath = [IO.Path]::GetDirectoryName($openPath)
        if ($openPath.Length -le $rootT.Length) { $openPath = ''; break }
    }
    Invoke-MoveRows $rows { param($r) Join-Path ([string]$r['이동할 위치']) ([string]$r['이름']) } '정리 실행' $root $openPath
}

function Action-MoveTo {
    $root = Get-Root; if (-not $root) { return }
    $rows = Get-CheckedRows
    if ($rows.Count -eq 0) { Show-Msg '체크된 항목이 없습니다.'; return }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '체크한 항목을 옮길 폴더를 고르세요'
    $dlg.SelectedPath = $root
    if ((Show-ModalDialog $dlg) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $target = $dlg.SelectedPath
    if (-not (Confirm-Msg ("체크한 {0:N0}개 항목을 아래 폴더로 옮깁니다.`n`n{1}`n`n진행할까요?" -f $rows.Count, $target))) { return }
    Invoke-MoveRows $rows { param($r) Join-Path $target ([string]$r['이름']) } '지정 폴더로 이동' $root $target
}



function Action-Export {
    if (-not (Assert-LicensedAction '목록 저장 (CSV)')) { return }
    if($script:SimilaritySession) { Export-AllSimilarity; return }
    if ($table.Rows.Count -eq 0) { Show-Msg '저장할 목록이 없습니다.'; return }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'CSV 파일 (엑셀에서 열림)|*.csv'
    $dlg.FileName = '파일목록_{0}.csv' -f (Get-Date -Format 'yyyyMMdd_HHmm')
    if ((Show-ModalDialog $dlg) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $out = foreach ($r in $table.Rows) {
        [pscustomobject]@{
            '체크' = $(if ($r['선택']) { 'O' } else { '' })
            '그룹' = $r['그룹']; '이름' = $r['이름']; '폴더' = $r['폴더']
            '크기(MB)' = $r['크기(MB)']; '크기(바이트)' = $r['크기(바이트)']; '수정일' = ([datetime]$r['수정일']).ToString('yyyy-MM-dd HH:mm')
            '비고' = $r['비고']; '이동할 위치' = $r['이동할 위치']
        }
    }
    $out | Export-Csv -LiteralPath $dlg.FileName -NoTypeInformation -Encoding UTF8
    Set-Status ('목록을 저장했습니다: ' + $dlg.FileName)
}

function Set-AllChecks([bool]$v) {
    $script:Suspend = $true
    foreach ($r in $table.Rows) { $r['선택'] = $v -and -not ([string]$r['비고']).StartsWith('남김') }
    $script:Suspend = $false
    Update-Count
}

function Invoke-Safe([scriptblock]$sb) {
    if ($script:Busy) { return }
    try { & $sb }
    catch [OperationCanceledException] { End-Template '사용자가 중지했습니다. 현재까지 찾은 결과만 표시합니다.' }
    catch {
        try { $table.EndLoadData() } catch { }
        if (-not $grid.DataSource) { $grid.DataSource = $table; Format-Grid }
        Set-Busy $false
        Write-ErrLog '작업 중 오류' ($_.Exception.ToString() + "`r`n" + $_.ScriptStackTrace)
        Show-Msg ("오류가 발생했습니다. 프로그램은 계속 쓸 수 있습니다.`n`n{0}`n`n오류 기록: {1}" -f $_.Exception.Message, $script:ErrLog) 'Error'
    }
}

# ---------------------------------------------------------------------
#  화면 구성
# ---------------------------------------------------------------------
# Enterprise.ps1 기능 포함
# 파일 정리 도우미 공공기관판 - Windows PowerShell 5.1 / .NET Framework
# 네트워크 호출, 외부 모듈, 실행 파일 다운로드 없음.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$script:Evidence = @{}
$script:HashMemo = @{}
$script:References = @{}
$script:SessionRoot = ''
$script:PulseWatch = [Diagnostics.Stopwatch]::StartNew()
function Pulse([string]$message) {
    if ($script:PulseWatch.ElapsedMilliseconds -ge 120) {
        Set-Status $message
        $script:PulseWatch.Restart()
    }
    if ($script:Cancel) { throw [OperationCanceledException]::new('사용자가 중지했습니다.') }
}
function Assert-UserPath([string]$path, [string]$root) {
    $p = [IO.Path]::GetFullPath($path)
    $r = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'
    if (-not $p.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { throw '선택한 폴더 밖의 경로입니다.' }
    foreach ($protected in $script:Protected) {
        $q = [IO.Path]::GetFullPath($protected).TrimEnd('\')
        if ($p.Equals($q,[StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($q+'\',[StringComparison]::OrdinalIgnoreCase)) { throw '시스템 보호 경로입니다.' }
    }
    $walk = $p
    while ($walk) {
        if (Test-PathAny $walk) {
            $attr = [IO.File]::GetAttributes($walk)
            if ($attr -band [IO.FileAttributes]::ReparsePoint) { throw '연결 폴더·연결 파일·클라우드 자리표시자는 처리하지 않습니다.' }
        }
        $walk = [IO.Path]::GetDirectoryName($walk.TrimEnd('\'))
    }
    return $p
}
function Get-SafeDigest([string]$path, [bool]$sample = $false) {
    $fi = [IO.FileInfo]::new($path)
    $stamp = '{0}|{1}|{2}|{3}' -f $path,$fi.Length,$fi.LastWriteTimeUtc.Ticks,$sample
    # 세션 내부 캐시: 새 검사에서 초기화. 정리 직전에는 캐시를 사용하지 않음.
    if ($script:HashMemo.ContainsKey($stamp)) { return $script:HashMemo[$stamp] }
    $stream = $null; $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $stream = [IO.File]::Open($path,'Open','Read','Read')
        $buf = New-Object byte[] (1MB)
        if ($sample) {
            foreach ($offset in @(0, [math]::Max(0,[long]($stream.Length/2)-32768), [math]::Max(0,$stream.Length-65536))) {
                Pulse ('빠른 후보 비교: '+$fi.Name)
                $stream.Position = $offset
                $n = $stream.Read($buf,0,65536)
                [void]$sha.TransformBlock($buf,0,$n,$buf,0)
            }
        } else {
            while (($n = $stream.Read($buf,0,$buf.Length)) -gt 0) {
                Pulse ('전체 내용 확인: '+$fi.Name)
                [void]$sha.TransformBlock($buf,0,$n,$buf,0)
            }
        }
        [void]$sha.TransformFinalBlock($buf,0,0)
        $fi.Refresh()
        if ($stamp -ne ('{0}|{1}|{2}|{3}' -f $path,$fi.Length,$fi.LastWriteTimeUtc.Ticks,$sample)) { throw '검사 중 파일이 변경되었습니다.' }
        $h = [BitConverter]::ToString($sha.Hash).Replace('-','')
        $script:HashMemo[$stamp] = $h
        return $h
    } finally { if ($stream) { $stream.Dispose() }; $sha.Dispose() }
}
# 기존 사본 이름 검사도 취소 가능한 SHA-256으로 통일합니다.
function Get-Hash($algo, [string]$path) {
    try { return Get-SafeDigest $path } catch [OperationCanceledException] { throw } catch { Write-ErrLog '해시 실패' ($path+': '+$_.Exception.Message); return $null }
}
function Find-Duplicates {
    $script:HashMemo = @{}; $script:References = @{}
    $ctx = Start-Template '정확한 중복' '파일 내용을 처음부터 끝까지 비교합니다. 같은 내용의 파일은 한 개를 남기고 나머지를 미리 선택합니다. 필요한 사본은 체크를 풀어 주세요.'
    if (-not $ctx) { return }
    $script:DuplicateReadFailures=0
    $sizes = @{}; $gid=0; $extra=0L; $failed=0
    foreach ($f in $ctx.Scan.Files) {
        Pulse '파일 크기로 후보 분류 중'
        if ($f.Length -eq 0 -or $f.Length -lt ([long]$numMinDup.Value*1KB)) { continue }
        $key = [string]$f.Length
        if (-not $sizes.ContainsKey($key)) { $sizes[$key] = [Collections.Generic.List[IO.FileInfo]]::new() }
        $sizes[$key].Add($f)
    }
    foreach ($bucket in $sizes.Values) {
        if ($bucket.Count -lt 2) { continue }
        $samples = @{}
        foreach ($f in $bucket) {
            try { $h = Get-SafeDigest $f.FullName $true } catch [OperationCanceledException] { throw } catch { $failed++; continue }
            if (-not $samples.ContainsKey($h)) { $samples[$h] = [Collections.Generic.List[IO.FileInfo]]::new() }
            $samples[$h].Add($f)
        }
        foreach ($candidate in $samples.Values) {
            if ($candidate.Count -lt 2) { continue }
            $full = @{}
            foreach ($f in $candidate) {
                try { $h = Get-SafeDigest $f.FullName } catch [OperationCanceledException] { throw } catch { $failed++; continue }
                if (-not $full.ContainsKey($h)) { $full[$h] = [Collections.Generic.List[IO.FileInfo]]::new() }
                $full[$h].Add($f)
            }
            foreach ($same in $full.Values) {
                if ($same.Count -lt 2) { continue }
                $gid++; $sorted = @(Sort-KeepFirst $same $cmbKeep.SelectedIndex)
                for ($i=0; $i -lt $sorted.Count; $i++) {
                    $note = '추천 - 내용이 같은 사본입니다. 한 개는 남깁니다.'
                    if ($i -eq 0) { $note = '남김 - 같은 내용의 파일 중 이 파일을 보관합니다.' }
                    else { $extra += $sorted[$i].Length; $script:References[$sorted[$i].FullName] = $sorted[0].FullName }
                    Add-Row $false ('중복 #'+$gid) $sorted[$i] $note ''
                }
            }
        }
    }
    $script:DuplicateReadFailures=$failed
    End-Template ('중복 {0}그룹 / 사본 합계 {1:N1}MB / 읽기 실패 {2}개. 격리 이동만으로 여유 공간이 늘지는 않습니다.' -f $gid,($extra/1MB),$failed)
}
function Get-NormalName($f) {
    $s = Get-VersionBase ([IO.Path]::GetFileNameWithoutExtension($f.Name))
    $s = [regex]::Replace($s,$CopyRegex,'${base}')
    return [regex]::Replace($s.Normalize().ToLowerInvariant(),'[\s_\-\(\)\[\]\.]+','')
}
function Get-TokenSet([string]$text) {
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $t = [regex]::Replace($text.Normalize().ToLowerInvariant(),'\s+',' ').Trim()
    if ($t.Length -lt 3) { [void]$set.Add($t) }
    else { for ($i=0; $i -lt $t.Length-2; $i++) { [void]$set.Add($t.Substring($i,3)) } }
    return ,$set
}
function Get-Jaccard($a,$b) {
    if ($a.Count -eq 0 -or $b.Count -eq 0) { return 0.0 }
    $hit=0; foreach ($t in $a) { if ($b.Contains($t)) { $hit++ } }
    return $hit / [double]($a.Count+$b.Count-$hit)
}
function Read-OfficeDocumentText($f) {
    # 파서 부하 제한: 원본 20MB, XML 해제 총 4MB, 비교 문자열 20,000자.
    if ($f.Length -gt 20MB) { return $null }
    if ($f.Extension -in @('.txt','.csv')) {
        return Read-PlainDocumentText $f.FullName
    }
    if ($f.Extension -notin @('.docx','.xlsx','.pptx','.hwpx')) { return $null }
    $zip = [IO.Compression.ZipFile]::OpenRead($f.FullName)
    try {
        $builder = [Text.StringBuilder]::new(); $bytes=0L
        foreach ($e in $zip.Entries) {
            Pulse ('문서 내용 읽는 중: '+$f.Name)
            if ($e.FullName -notmatch '^(word/document\.xml|xl/sharedStrings\.xml|xl/worksheets/sheet\d+\.xml|ppt/slides/slide\d+\.xml|Contents/section\d+\.xml)$') { continue }
            $bytes += $e.Length
            if ($bytes -gt 4MB) { throw '문서 내부 자료가 너무 커서 이번 본문 검사에서 제외했습니다.' }
            $settings = [Xml.XmlReaderSettings]::new(); $settings.DtdProcessing='Prohibit'; $settings.XmlResolver=$null; $settings.MaxCharactersInDocument=4MB
            $stream=$e.Open(); $xr=$null
            try {
                $xr=[Xml.XmlReader]::Create($stream,$settings)
                while ($xr.Read()) {
                    if ($xr.NodeType -eq [Xml.XmlNodeType]::Text -or $xr.NodeType -eq [Xml.XmlNodeType]::CDATA) {
                        [void]$builder.Append($xr.Value)
                    } elseif ($xr.NodeType -eq [Xml.XmlNodeType]::Element -and $xr.LocalName -in @('br','cr','tab')) {
                        if ($xr.LocalName -eq 'tab') { [void]$builder.Append("`t") } else { [void]$builder.Append("`n") }
                    } elseif ($xr.NodeType -eq [Xml.XmlNodeType]::EndElement -and $xr.LocalName -in @('p','tr','row','si','tc','c','sec')) {
                        if ($xr.LocalName -in @('tc','c')) { [void]$builder.Append("`t") }
                        else { [void]$builder.Append("`n") }
                    }
                    if ($builder.Length -ge 40000) { break }
                }
            } finally { if ($xr) { $xr.Dispose() }; $stream.Dispose() }
            if ($builder.Length -ge 40000) { break }
        }
        $s=$builder.ToString() -replace "[ \t]+\r?\n", "`n" -replace "\n{3,}", "`n`n"
        if ($s.Length -gt 40000) { $s=$s.Substring(0,40000) }
        return $s.Trim()
    } finally { $zip.Dispose() }
}
function Action-Recycle {
    Show-Msg "[최종 폐기 안내]`n`n1. 정리한 파일은 대상 폴더 안의 _삭제예정 폴더에 보관됩니다. 자동으로 삭제하지 않습니다.`n2. 보관할 자료가 없는지 확인하고, 기관의 기록물 보존·폐기 기준을 확인한 뒤 [삭제예정 관리]에서 항목을 선택해 휴지통으로 보내거나 사용자가 직접 삭제할 수 있습니다.`n3. 삭제 후에는 이 도우미의 [마지막 이동 되돌리기]로 복구할 수 없습니다.`n4. 휴지통으로 삭제했다면 휴지통까지 비워야 디스크의 빈 공간이 확보됩니다.`n`n이 기능은 별도 백업 복사본을 만들지 않습니다. 디스크 고장에 대비한 백업은 따로 필요합니다."
}
function Add-Journal([string]$path,$record) {
    $json=$record | ConvertTo-Json -Compress -Depth 5
    $writer=[IO.StreamWriter]::new($path,$true,[Text.UTF8Encoding]::new($true))
    try { $writer.WriteLine($json); $writer.Flush(); $writer.BaseStream.Flush($true) } finally { $writer.Dispose() }
}
function Move-One([string]$src,[string]$dest) {
    # 기록된 목적지와 실제 이동 목적지가 반드시 같아야 합니다.
    if (Test-PathAny $dest) { throw '목적지에 이미 파일이 있습니다. 덮어쓰지 않습니다.' }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
    if ([IO.Directory]::Exists($src)) { [IO.Directory]::Move($src,$dest) }
    else { [IO.File]::Move($src,$dest) }
    return $dest
}
function Invoke-MoveRows($rows,[scriptblock]$destFor,[string]$actionName,[string]$root,[string]$openAfter='') {
    Set-Busy $true
    $done=[Collections.ArrayList]::new(); $errs=[Collections.ArrayList]::new()
    $logDir=Join-Path $root $script:LogName
    [void](Assert-UserPath $logDir $root)
    [void][IO.Directory]::CreateDirectory($logDir)
    $journal=Join-Path $logDir ((Get-Date -Format 'yyyyMMdd_HHmmss_fffffff')+'_'+[guid]::NewGuid().ToString('N')+'.jsonl')
    $selected=@{}; foreach ($r in $rows) { $selected[[string]$r['전체경로']]=$true }
    foreach ($row in $rows) {
        if ($script:Cancel) { break }
        $src=[string]$row['전체경로']
        try {
            Pulse ('이동 전 확인: '+$src)
            [void](Assert-UserPath $src $root)
            if(Test-ComparisonOnly $src) { throw '비교 폴더의 파일은 이동할 수 없습니다.' }
            if (([string]$row['비고']).StartsWith('남김')) { throw '기준 파일은 이동할 수 없습니다.' }
            if ($script:References.ContainsKey($src)) {
                $ref=$script:References[$src]
                if ($selected.ContainsKey($ref) -or -not [IO.File]::Exists($ref)) { throw '남길 기준 파일이 없거나 함께 선택되었습니다.' }
                $script:HashMemo=@{}
                if ((Get-SafeDigest $src) -ne (Get-SafeDigest $ref)) { throw '중복 내용이 변경되었습니다. 다시 검사하세요.' }
            }
            $fi=Get-Item -LiteralPath $src -Force -ErrorAction Stop
            $digest=''; $length=0L
            if ($fi -is [IO.DirectoryInfo]) {
                if ($fi.GetFileSystemInfos().Count -ne 0) { throw '실제 빈 폴더만 이동 가능합니다. 비어 있지 않습니다.' }
            } else {
                if ($fi.Length -ne [long]$row['크기(바이트)'] -or $fi.LastWriteTime -ne [datetime]$row['수정일']) { throw '검사 후 파일이 변경되었습니다. 다시 검사하세요.' }
                $script:HashMemo=@{}; $digest=Get-SafeDigest $src; $length=$fi.Length
            }
            $dest=Get-UniquePath (& $destFor $row)
            [void](Assert-UserPath $dest ([IO.Path]::GetPathRoot($dest)))
            if ([IO.Path]::GetPathRoot($src) -ne [IO.Path]::GetPathRoot($dest)) { throw '복구 신뢰성을 위해 같은 드라이브 이동만 지원합니다.' }
            $id=[guid]::NewGuid().ToString('N')
            $rec=[ordered]@{Id=$id;State='intent';Source=$src;Destination=$dest;Hash=$digest;Length=$length;Directory=($fi -is [IO.DirectoryInfo]);Time=(Get-Date).ToString('o')}
            Add-Journal $journal $rec
            $why=Get-LockReason $src; if ($why) { throw $why }
            # 정리 직전 메타데이터를 다시 확인합니다.
            $fi.Refresh()
            if (-not $fi.Exists -or (($fi -is [IO.FileInfo]) -and ($fi.Length -ne $length -or $fi.LastWriteTime -ne [datetime]$row['수정일']))) { throw '이동 직전 파일이 변경되었습니다.' }
            $actual=Move-One $src $dest
            if ($actual -ne $dest) { throw ('대상 충돌로 위치 변경: '+$actual) }
            Add-Journal $journal @{Id=$id;State='done'}
            [void]$done.Add($row)
        } catch [OperationCanceledException] { break } catch { [void]$errs.Add($src+' -> '+$_.Exception.Message) }
    }
    if($done.Count -gt 0 -and $actionName -eq '삭제예정 폴더로 이동'){Update-QuarantineHistory $root}
    Update-QuarantineIndicator
    Finish-Action $done $errs $actionName
}
function Action-Undo {
    $root=Get-Root; if (-not $root) { return }
    $dir=Join-Path $root $script:LogName
    if (-not [IO.Directory]::Exists($dir)) { Show-Msg '복구 기록이 없습니다.'; return }
    $last=Get-ChildItem -LiteralPath $dir -Filter '*.jsonl' | Where-Object { $_.Name -notlike '*.restored.jsonl' } | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $last) { Show-Msg '복구할 새 작업 기록이 없습니다.'; return }
    if (-not (Confirm-Msg ("최근 작업을 복구합니다. 원래 위치에 파일이 있으면 덮어쓰지 않습니다.`n"+$last.Name))) { return }
    Set-Busy $true; $ok=0; $failed=0
    $records=@(Get-Content -LiteralPath $last.FullName -Encoding UTF8 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { throw '작업 기록이 손상되어 복구를 중단합니다.' } })
    $restored=@{}; foreach ($rec in $records) { if ($rec.State -eq 'restored') { $restored[$rec.Id]=$true } }
    $intents=@($records | Where-Object State -eq 'intent'); [array]::Reverse($intents)
    foreach ($rec in $intents) {
        if ($restored.ContainsKey($rec.Id)) { continue }
        try {
            Pulse '복구 대상 검증 중'
            [void](Assert-UserPath $rec.Source $root)
            if((Test-ComparisonOnly $rec.Source) -or (Test-ComparisonOnly $rec.Destination)) { throw '현재 비교 폴더로 지정된 위치는 변경할 수 없습니다. 비교 폴더 지정부터 해제해 주세요.' }
            [void](Assert-UserPath $rec.Destination ([IO.Path]::GetPathRoot($rec.Destination)))
            if ((Test-PathAny $rec.Source) -and -not (Test-PathAny $rec.Destination)) { Add-Journal $last.FullName @{Id=$rec.Id;State='restored'}; continue }
            if (Test-PathAny $rec.Source) { throw '원래 위치 충돌' }
            if (-not (Test-PathAny $rec.Destination)) { throw '격리 파일 없음' }
            if ($rec.Directory) { if ([IO.Directory]::GetFileSystemEntries($rec.Destination).Count -gt 0) { throw '격리 폴더 내용 변경' } }
            else { $script:HashMemo=@{}; if ((Get-SafeDigest $rec.Destination) -ne $rec.Hash) { throw '격리 후 내용 변경' } }
            [void](Move-One $rec.Destination $rec.Source)
            Add-Journal $last.FullName @{Id=$rec.Id;State='restored'}; $ok++
        } catch [OperationCanceledException] { $failed++; break } catch { $failed++; Write-ErrLog '복구 실패' ($rec.Source+': '+$_.Exception.Message) }
    }
    if ($failed -eq 0 -and -not $script:Cancel) { Rename-Item -LiteralPath $last.FullName -NewName ($last.BaseName+'.restored.jsonl') }
    $script:Cache=$null; Set-Busy $false
    Show-Msg ('복구 {0}개 / 실패 {1}개. 실패 항목은 기록을 보존하여 다시 시도할 수 있습니다.' -f $ok,$failed)
}
function Show-DiskHelp {
    Show-Msg "권장 순서: 큰 파일 → 정확한 중복 → 유사 후보 → 임시 파일 검토.`n`n삭제예정 폴더는 같은 디스크이므로 이동만으로 여유 공간은 늘지 않습니다.`n기록물 보존기간·기관 폐기 절차를 확인한 뒤 최종 폐기하세요.`n`nWindows 디스크 정리: Win+R → cleanmgr (외부 다운로드 없음).`n시스템 캐시 정리는 Windows 기본 도구에서 항목별로 확인하세요.`n프로그램은 Windows·설치 폴더·앱 데이터·연결 경로를 제외합니다."
}
function Show-FolderUsage {
    $ctx=Start-Template '폴더별 용량' '검사 대상 사용자 파일의 폴더별 합계입니다. 시스템·제외 파일 용량은 포함하지 않습니다.'
    if (-not $ctx) { return }
    $totals=@{}
    foreach ($f in $ctx.Scan.Files) {
        Pulse '폴더별 용량 계산 중'
        $path=$f.DirectoryName
        while ($path -and $path.Length -ge $ctx.Root.TrimEnd('\').Length) {
            if (-not $totals.ContainsKey($path)) { $totals[$path]=0L }; $totals[$path]+=$f.Length
            if ($path.TrimEnd('\') -eq $ctx.Root.TrimEnd('\')) { break }; $path=[IO.Path]::GetDirectoryName($path)
        }
    }
    End-Template '용량 상위 30개 폴더 (하위 폴더 포함 합계)'
    $lines=$totals.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 30 | ForEach-Object { '{0:N1} MB  {1}' -f ($_.Value/1MB),$_.Key }
    Show-Msg ($lines -join "`n")
}

# UX.ps1 기능 포함
# 추천 흐름 및 화면 구성. 외부 리소스를 사용하지 않습니다.
function Run-Batch {
    Find-Duplicates
    if ($script:Cancel -or -not $script:Cache) { return }
    Set-Busy $true
    try {
        $scan=$script:Cache; $caches=0; $empty=0
        foreach ($f in $scan.Junk) {
            Pulse '정리 추천 항목 확인 중'
            if ($f.Name -notin @('Thumbs.db','ehthumbs.db','.DS_Store')) { continue }
            if ($f.LastWriteTime -gt (Get-Date).AddDays(-7)) { continue }
            if (Get-LockReason $f.FullName) { continue }
            Add-Row $true '추천 · 미리보기 임시 파일' $f '추천 - 7일 지난 사진 미리보기·폴더 표시용 임시 파일' ''; $caches++
        }
        foreach ($d in $scan.Dirs) {
            Pulse '빈 폴더 확인 중'
            try {
                if ($d.GetFileSystemInfos().Count -ne 0) { continue }
                Add-Row $true '추천 · 빈 폴더' $d (Get-EmptyFolderNote $scan.Root) ''; $empty++
            } catch { }
        }
        $lblInfo.Text="추천 항목을 미리 체크했습니다. 남길 파일은 선택하지 않고 보관 대상으로 표시합니다. 제외할 항목만 체크를 풀어 주세요.`n추천: 정확한 중복 사본 + 7일 지난 미리보기 임시 파일 + 실제 빈 폴더. 유사 파일·버전·자동저장 파일은 별도로 검토하세요."
        End-Template ('추천 범위 검사 끝남 · 미리보기 임시 파일 {0}개 · 빈 폴더 {1}개 · 유사 파일·대용량 파일은 별도 검사하세요.' -f $caches,$empty)
    } catch [OperationCanceledException] { End-Template '검사를 중지했습니다. 현재까지 찾은 결과를 확인하세요.'; throw }
}
function Restore-Recommendations {
    $script:Suspend=$true
    foreach ($r in $table.Rows) { $r['선택']=([string]$r['비고']).StartsWith('추천 -') }
    $script:Suspend=$false; Update-Count
}
function Test-BulkSelectionSafe {
    if($table.Rows.Count -eq 0) { return $false }
    $groups=@{}
    foreach($r in $table.Rows) {
        $key=[string]$r['그룹']
        if($key -notmatch '^(같은 내용 \d+|중복 #\d+.*|버전 #\d+.*)$') { return $false }
        if(-not $groups.ContainsKey($key)) { $groups[$key]=$false }
        if(([string]$r['비고']).StartsWith('남김')) { $groups[$key]=$true }
    }
    foreach($hasKeep in $groups.Values) { if(-not $hasKeep) { return $false } }
    return $true
}
function Set-ChecksExceptKeep {
    if(-not (Test-BulkSelectionSafe)) { Show-Msg '남길 파일이 지정되지 않은 결과에서는 한꺼번에 선택할 수 없습니다. 내용을 확인한 뒤 필요한 항목만 직접 선택해 주세요.'; return }
    $script:Suspend=$true
    foreach($r in $table.Rows) { $r['선택']=-not ([string]$r['비고']).StartsWith('남김') }
    $script:Suspend=$false; Update-Count
}
function Get-EmptyFolderNote([string]$root) {
    if($root.TrimEnd('\') -eq ([IO.Path]::GetPathRoot($root)).TrimEnd('\')) { return '직접 확인 - 드라이브 전체 검사에서는 빈 폴더를 미리 선택하지 않습니다.' }
    return '추천 - 현재 파일·하위 폴더가 없는 폴더'
}
function Find-EmptyDirs {
    $ctx=Start-Template '빈 폴더' '현재 파일과 하위 폴더가 없는 폴더를 미리 선택합니다. 폴더 이름이 필요한 경우 체크를 풀어 주세요.'
    if (-not $ctx) { return }; $count=0
    foreach ($d in $ctx.Scan.Dirs) {
        Pulse '빈 폴더 검사 중'
        try {
            if ($d.GetFileSystemInfos().Count -eq 0) { Add-Row $true '추천 · 빈 폴더' $d (Get-EmptyFolderNote $ctx.Root) ''; $count++ }
        } catch { }
    }
    End-Template ('빈 폴더 '+$count+'개를 찾았습니다. 드라이브 전체 검사에서는 직접 선택하세요.')
}
function Find-Junk {
    $ctx=Start-Template '임시 파일 검토' '7일 지난 파일만 표시합니다. 사진 미리보기용 임시 파일만 추천하며, 자동저장·잠금 파일은 직접 확인합니다.'
    if (-not $ctx) { return }; $count=0
    foreach ($f in $ctx.Scan.Junk) {
        Pulse '임시 후보 확인 중'
        if ($f.LastWriteTime -gt (Get-Date).AddDays(-7)) { continue }
        $note='검토 필요 - 자동저장·편집·복구에 필요한지 확인'
        if ($f.Name -in @('Thumbs.db','ehthumbs.db','.DS_Store') -and -not (Get-LockReason $f.FullName)) { $note='추천 - 7일 지난 사진 미리보기·폴더 표시용 임시 파일' }
        $isRec = $note.StartsWith('추천 -'); Add-Row $isRec '임시 파일 후보' $f $note ''; $count++
    }
    End-Template ('임시 후보 '+$count+'개. 추천하는 미리보기 임시 파일만 선택했습니다.')
}
function Format-UXGrid {
    $grid.Columns['크기(바이트)'].Visible=$false
    $grid.Columns['이동할 위치'].Visible=(@($table.Rows | Where-Object { [string]$_['이동할 위치'] }).Count -gt 0)
    $grid.Columns['선택'].HeaderText='이동'
    $grid.Columns['비고'].HeaderText='처리 안내'
    foreach($row in $grid.Rows) {
        if($row.DataBoundItem) { $row.Cells['선택'].ReadOnly=([string]$row.DataBoundItem.Row['비고']).StartsWith('남김') }
    }
    Update-PathPreview
}

function Show-Count {
    $countLabel.Text='결과 {0:N0}개 | 선택 {1:N0}개' -f $table.Rows.Count,$script:SelCount
    if($script:SimilaritySession) { $countLabel.Text='현재 쪽 {0:N0}행 | 선택 파일 {1:N0}개' -f $table.Rows.Count,$script:SelCount }
    if ($script:SummaryTitle) {
        $script:SummaryTitle.Text='선택한 항목 {0:N0}개 · {1:N1} MB' -f $script:SelCount,$script:SelMB
        if ($script:Busy) { $script:SummarySub.Text='검사 중입니다. 중지 버튼으로 멈출 수 있습니다.' }
        elseif ($table.Rows.Count -eq 0) { $script:SummarySub.Text='폴더 선택 → 파일 정리 → 선택한 항목 정리' }
        elseif ($script:SelCount -eq 0) { $script:SummarySub.Text='선택한 항목이 없습니다. 추천이 없거나 검토가 필요한 결과입니다.' }
        else { $script:SummarySub.Text='선택한 항목은 _삭제예정 폴더로 옮겨 둡니다. 옮기는 것만으로 디스크의 빈 공간이 늘지는 않습니다.' }
        $btnTrash.Text='선택한 항목 정리 ({0:N0})' -f $script:SelCount
        $btnTrash.Enabled=(-not $script:Busy -and $script:SelCount -gt 0)
    }
    if($btnExKeep) { $btnExKeep.Enabled=(-not $script:Busy -and (Test-BulkSelectionSafe)) }
}
function Initialize-CleanerUX {

    $form.BackColor=[Drawing.SystemColors]::Control
    $form.Size=[Drawing.Size]::new(1380,900)
    $form.MinimumSize=[Drawing.Size]::new(1120,780)
    $form.AutoScaleMode='Dpi'
    $top.Height=46; $top.BackColor=[Drawing.SystemColors]::Control
    $lbl.Text='① 대상 폴더'; $lbl.Location='16,15'
    $txtRoot.Location='108,11'; $txtRoot.Width=620
    $btnBrowse.Text='폴더 선택'; $btnBrowse.Location='740,9'
    $btnOpenRoot.Text='폴더 열기'; $btnOpenRoot.Location='842,9'
    $btnRescan.Visible=$false
    # 기준값은 [검사 기준]에서 펼쳐 보도록 합니다.
    foreach ($c in @($lblL,$numLarge,$lblO,$numOld,$lblK,$cmbKeep,$lblM,$numMinDup,$chkOpen)) { $c.Visible=$false }
    $script:SettingsButton=[Windows.Forms.Button]::new()
    $script:SettingsButton.Text='검사 기준 ▾'; $script:SettingsButton.Size='110,29'
    $script:SettingsButton.Location='938,9'
    $script:SettingsButton.Add_Click({
        $expanded=($top.Height -eq 46)
        $top.Height=$(if($expanded){116}else{46})
        foreach ($c in @($lblL,$numLarge,$lblO,$numOld,$lblK,$cmbKeep,$lblM,$numMinDup,$chkOpen)) { $c.Visible=$expanded }
        $script:SettingsButton.Text=$(if($expanded){'검사 기준 ▴'}else{'검사 기준 ▾'})
    })
    $top.Controls.Add($script:SettingsButton)
    # 간단한 다음 단계와 선택 합계를 항상 표시합니다.
    $hero=[Windows.Forms.Panel]::new(); $hero.Dock='Top'; $hero.Height=88
    $hero.BackColor=[Drawing.SystemColors]::Control; $hero.BorderStyle='None'
    $script:SummaryTitle=[Windows.Forms.Label]::new(); $script:SummaryTitle.ForeColor=[Drawing.SystemColors]::ControlText
    $script:SummaryTitle.Font=[Drawing.Font]::new('Malgun Gothic',11,[Drawing.FontStyle]::Bold)
    $script:SummaryTitle.Location='342,18'; $script:SummaryTitle.Size='500,26'
    $script:SummarySub=[Windows.Forms.Label]::new(); $script:SummarySub.ForeColor=[Drawing.SystemColors]::ControlText
    $script:SummarySub.Location='18,55'; $script:SummarySub.Size='800,27'
    $script:RecommendButton=[Windows.Forms.Button]::new()
    $script:RecommendButton.Text='② 추천 검사 시작'; $script:RecommendButton.Size='214,34'
    $script:RecommendButton.Font=[Drawing.Font]::new('Malgun Gothic',11,[Drawing.FontStyle]::Bold)
    $script:RecommendButton.BackColor=[Drawing.Color]::White
    $script:RecommendButton.ForeColor=[Drawing.SystemColors]::ControlText
    $script:RecommendButton.Anchor='Top,Right'; $script:RecommendButton.Location=[Drawing.Point]::new(($form.ClientSize.Width-238),14)
    $script:RecommendButton.Add_Click({ Invoke-Safe { Run-Batch } })
    $hero.Controls.AddRange(@($script:SummaryTitle,$script:SummarySub,$script:RecommendButton))
    $form.Controls.Add($hero)
    $form.Controls.SetChildIndex($top,($form.Controls.Count-1))
    $script:RecommendButton.Left=$hero.ClientSize.Width-238
    $hero.Add_Resize({
        $script:RecommendButton.Left=$script:RecommendButton.Parent.ClientSize.Width-238
        $script:SummaryTitle.Width=[math]::Max(280,$script:RecommendButton.Left-42)
        $script:SummarySub.Width=[math]::Max(400,$script:RecommendButton.Left-42)
    })
    $lblInfo.Height=57; $lblInfo.Padding='18,10,12,3'
    $lblInfo.Text="추천 검사로 시작하세요. 정확한 중복 사본·오래된 미리보기 임시 파일·빈 폴더를 미리 선택합니다.`n이동 전 확인 창이 나오며, 작업 후 [되돌리기]로 복구할 수 있습니다. 기록물 폐기 여부는 기관 기준에 따라 확인하세요."
    $left.Width=205; $left.BackColor=[Drawing.SystemColors]::Control
    foreach ($b in $tplButtons) { $b.FlatStyle='Standard'; $b.UseVisualStyleBackColor=$true; $b.FlatAppearance.BorderColor=[Drawing.SystemColors]::ControlDark; $b.Height=36 }
    $tplButtons[0].Text='파일 정리'; $tplButtons[0].Height=44
    $tip.SetToolTip($tplButtons[0],'중복 사본, 오래된 미리보기 임시 파일, 실제 빈 폴더를 찾아 미리 선택합니다.')
    $grid.BorderStyle='Fixed3D'; $grid.RowTemplate.Height=32
    $grid.AllowUserToResizeRows=$false; $grid.AutoSizeRowsMode='None'
    $grid.EnableHeadersVisualStyles=$true; $grid.ColumnHeadersHeight=38
    $grid.ColumnHeadersDefaultCellStyle.BackColor=[Drawing.SystemColors]::Control
    $grid.ColumnHeadersDefaultCellStyle.ForeColor=[Drawing.SystemColors]::ControlText
    $grid.DefaultCellStyle.SelectionBackColor=[Drawing.SystemColors]::Highlight
    $grid.DefaultCellStyle.SelectionForeColor=[Drawing.SystemColors]::HighlightText
    $grid.GridColor=[Drawing.SystemColors]::ControlLight
    $grid.Add_CellFormatting({
        param($s,$e)
        if ($e.RowIndex -lt 0) { return }
        $r=$grid.Rows[$e.RowIndex].DataBoundItem
        if (-not $r) { return }; $note=[string]$r.Row['비고']
        $style=$grid.Rows[$e.RowIndex].DefaultCellStyle
        if ($note.StartsWith('남김')) { $style.BackColor=[Drawing.SystemColors]::ControlLight; $style.ForeColor=[Drawing.SystemColors]::GrayText }
        elseif ($note.StartsWith('추천 -')) { $style.BackColor=[Drawing.SystemColors]::Window; $style.ForeColor=[Drawing.SystemColors]::WindowText }
        else { $style.BackColor=[Drawing.Color]::White; $style.ForeColor=[Drawing.SystemColors]::WindowText }
        $grid.Rows[$e.RowIndex].Cells['선택'].ReadOnly=$note.StartsWith('남김')
    })
    $grid.Add_CellBeginEdit({
        param($s,$e)
        if($e.RowIndex -lt 0 -or $grid.Columns[$e.ColumnIndex].Name -ne '선택') { return }
        $bound=$grid.Rows[$e.RowIndex].DataBoundItem
        if($bound -and ([string]$bound.Row['비고']).StartsWith('남김')) { $e.Cancel=$true }
    })
    # 자주 쓰는 작업은 첫 줄에, 정리 계획·선택 도구는 두 번째 줄에 표시합니다.
    $bottom.Height=104; $bottom.BackColor=[Drawing.SystemColors]::Control; $bottom.Padding='16,10,8,4'
    $bottom.Controls.Clear()
    $btnTrash.Size='264,40'; $btnTrash.Font=[Drawing.Font]::new('Malgun Gothic',10,[Drawing.FontStyle]::Bold)
    $btnTrash.BackColor=[Drawing.SystemColors]::Control; $btnTrash.ForeColor=[Drawing.SystemColors]::ControlText
    $btnUndo.Text='마지막 이동 되돌리기'; $btnUndo.Size='174,40'
    $btnExport.Text='목록 저장'; $btnExport.Size='100,40'
    $btnStop.Size='82,40'
    $restore=[Windows.Forms.Button]::new(); $restore.Text='추천 선택 복원'; $restore.Size='128,40'
    $restore.Add_Click({ if (-not $script:Busy) { Restore-Recommendations } })
    $btnNone.Text='선택 해제'; $btnNone.Size='96,40'
    $bottom.Controls.AddRange(@($btnTrash,$btnUndo,$restore,$btnNone,$btnExport,$btnStop))
    $bottom.SetFlowBreak($btnStop,$true)
    $btnOrg.Text='날짜·종류별 이동 실행'; $btnOrg.Size='180,32'
    $btnMove.Text='선택 항목 다른 폴더로'; $btnMove.Size='180,32'
    $btnBin.Text='최종 폐기 안내'; $btnBin.Size='125,32'
    $btnExKeep.Text='남김(기준 파일) 외 모두 선택'; $btnExKeep.Size='205,32'
    $tip.SetToolTip($btnExKeep,'유사 후보·예전 버전도 선택될 수 있습니다. 목록을 직접 검토한 경우에만 사용하세요.')
    $bottom.Controls.AddRange(@($btnOrg,$btnMove,$btnBin,$btnExKeep))
    $script:LockButtons += @($script:RecommendButton,$script:SettingsButton,$restore)
    $txtRoot.Add_TextChanged({
        if ($script:Busy) { return }
        $table.Clear(); $script:Cache=$null; $script:References=@{}; Update-Count
        $lblInfo.Text='대상 폴더가 바뀌었습니다. [파일 정리]을 눌러 새 폴더를 검사하세요.'
    })
    $tip.SetToolTip($btnTrash,'확인 창에서 개수와 위치를 확인한 뒤 이동합니다. 영구 삭제가 아닙니다.')
    Show-Count
}
function Initialize-ClassicAppearance {
    $form.Text="업무망 파일정리 도우미 $script:AppVersion"

    $form.Font=[Drawing.Font]::new('Malgun Gothic',9)
    $lblInfo.BackColor=[Drawing.SystemColors]::Control
    $lblInfo.ForeColor=[Drawing.SystemColors]::ControlText
    $lblInfo.BorderStyle='FixedSingle'
    $hero=$script:SummaryTitle.Parent
    $hero.Height=72
    $script:SummaryTitle.Location='18,14'; $script:SummaryTitle.Height=24
    $script:SummaryTitle.Width=[math]::Max(280,$script:RecommendButton.Left-42)
    $script:SummarySub.Top=44; $script:SummarySub.Height=22
    $script:SummarySub.Width=[math]::Max(400,$script:RecommendButton.Left-42)
    $logoPath=Join-Path $PSScriptRoot 'brand-logo.png'
    if ([IO.File]::Exists($logoPath)) {
        try {
            $source=[Drawing.Image]::FromFile($logoPath)
            try { $script:BrandImage=[Drawing.Bitmap]::new($source) } finally { $source.Dispose() }
            $script:BrandLogo=[Windows.Forms.PictureBox]::new()
            $script:BrandLogo.Image=$script:BrandImage
            # 하단 두 번째 버튼 줄의 우측 빈 영역에 비율을 유지해 작게 표시합니다.
            $script:BrandLogo.SizeMode='Zoom'
            $script:BrandLogo.Size='184,32'
            $script:BrandLogo.BorderStyle='None'
            $script:BrandLogo.BackColor=[Drawing.SystemColors]::Control
            $script:BrandLogo.TabStop=$false
            $script:BrandLogo.AccessibleName='기관 로고'
            $footerIndex=$form.Controls.GetChildIndex($bottom)
            $footer=[Windows.Forms.Panel]::new()
            $footer.Dock='Bottom'; $footer.Height=$bottom.Height
            $footer.BackColor=[Drawing.SystemColors]::Control
            $bottom.Dock='Fill'; $footer.Controls.Add($bottom)
            $form.Controls.Add($footer); $form.Controls.SetChildIndex($footer,$footerIndex)
            $footer.Controls.Add($script:BrandLogo)
            $script:BrandLogo.Anchor='Bottom,Right'
            $script:BrandLogo.Location=[Drawing.Point]::new(($footer.ClientSize.Width-200),($footer.ClientSize.Height-40))
            $script:BrandLogo.BringToFront()
            $form.Add_Disposed({ if ($script:BrandImage) { $script:BrandImage.Dispose(); $script:BrandImage=$null } })
        } catch { Write-ErrLog '로고 읽기 실패' $_.Exception.Message }
    }
    $controls=[Collections.Generic.Stack[Windows.Forms.Control]]::new(); $controls.Push($form)
    while ($controls.Count) {
        $control=$controls.Pop()
        if ($control -is [Windows.Forms.Button]) {
            $control.FlatStyle='Standard'; $control.ResetBackColor(); $control.ResetForeColor(); $control.UseVisualStyleBackColor=$true
        }
        foreach ($child in $control.Controls) { $controls.Push($child) }
    }
    $btnTrash.Text='선택한 항목 정리 (0)'
    $script:RecommendButton.Text='파일 정리'
    $script:RecommendButton.Font=[Drawing.Font]::new('Malgun Gothic',10,[Drawing.FontStyle]::Bold)
    if(-not [Windows.Forms.SystemInformation]::HighContrast) {
        $script:RecommendButton.FlatStyle='Flat'
        $script:RecommendButton.UseVisualStyleBackColor=$false
        $script:RecommendButton.BackColor=[Drawing.Color]::FromArgb(36,91,145)
        $script:RecommendButton.ForeColor=[Drawing.Color]::White
        $script:RecommendButton.FlatAppearance.BorderSize=1
        $script:RecommendButton.FlatAppearance.BorderColor=[Drawing.Color]::FromArgb(25,70,111)
        $script:RecommendButton.FlatAppearance.MouseOverBackColor=[Drawing.Color]::FromArgb(46,109,168)
        $script:RecommendButton.FlatAppearance.MouseDownBackColor=[Drawing.Color]::FromArgb(25,70,111)
        $script:RecommendButton.Add_EnabledChanged({
            param($sender,$e)
            if($sender.Enabled) {
                $sender.BackColor=[Drawing.Color]::FromArgb(36,91,145)
                $sender.ForeColor=[Drawing.Color]::White
                $sender.FlatAppearance.BorderColor=[Drawing.Color]::FromArgb(25,70,111)
            } else {
                $sender.BackColor=[Drawing.SystemColors]::Control
                $sender.ForeColor=[Drawing.SystemColors]::GrayText
                $sender.FlatAppearance.BorderColor=[Drawing.SystemColors]::ControlDark
            }
        })
    }

    $lbl.Text='정리할 폴더'
    $tip.SetToolTip($script:RecommendButton,'내용이 같은 사본과 오래된 미리보기 임시 파일, 빈 폴더를 찾아 미리 체크합니다.')
    $script:HeadlinePanel=[Windows.Forms.Panel]::new()
    $script:HeadlinePanel.Dock='Top'; $script:HeadlinePanel.Height=44
    $script:HeadlinePanel.Width=$form.ClientSize.Width
    $script:HeadlinePanel.BackColor=[Drawing.SystemColors]::Control
    $script:Headline=[Windows.Forms.Label]::new()
    $script:Headline.Text='파일 정리 도우미'
    $script:Headline.Font=[Drawing.Font]::new('Malgun Gothic',12,[Drawing.FontStyle]::Bold)
    $script:Headline.ForeColor=[Drawing.SystemColors]::ControlText
    $script:Headline.Location='18,10'; $script:Headline.Size=[Drawing.Size]::new(($form.ClientSize.Width-36),25)
    $headerLine=[Windows.Forms.Panel]::new(); $headerLine.Dock='Bottom'; $headerLine.Height=1; $headerLine.BackColor=[Drawing.SystemColors]::ControlDark
    $script:HeadlinePanel.Controls.AddRange(@($script:Headline,$headerLine))
    $script:HeadlinePanel.Add_Resize({
        $script:Headline.Width=$script:HeadlinePanel.ClientSize.Width-36
    })
    $form.Controls.Add($script:HeadlinePanel)
    $pathBar=[Windows.Forms.Panel]::new()
    $pathBar.Dock='Bottom'; $pathBar.Height=34; $pathBar.BackColor=[Drawing.SystemColors]::Control
    $script:PathPreviewLabel=[Windows.Forms.Label]::new()
    $script:PathPreviewLabel.Text='현재 파일 위치'; $script:PathPreviewLabel.Location='16,9'; $script:PathPreviewLabel.Size='104,20'
    $script:PathPreview=[Windows.Forms.TextBox]::new()
    $script:PathPreview.ReadOnly=$true; $script:PathPreview.BackColor=[Drawing.SystemColors]::Window
    $script:PathPreview.Location='124,5'; $script:PathPreview.Width=[math]::Max(200,$form.ClientSize.Width-140)
    $script:PathPreview.AccessibleName='선택한 파일의 전체 위치. Ctrl+A와 Ctrl+C로 복사할 수 있습니다.'
    $pathBar.Controls.AddRange(@($script:PathPreviewLabel,$script:PathPreview))
    $pathBar.Add_Resize({ $script:PathPreview.Width=[math]::Max(200,$script:PathPreview.Parent.ClientSize.Width-140) })
    $footerControl=$bottom.Parent
    if($footerControl -eq $form) { $footerControl=$bottom }
    $footerPosition=$form.Controls.GetChildIndex($footerControl)
    $form.Controls.Add($pathBar); $form.Controls.SetChildIndex($pathBar,$footerPosition)
    $tip.SetToolTip($script:PathPreview,'위 목록에서 항목을 고르면 전체 경로가 표시됩니다. Ctrl+A, Ctrl+C로 복사하세요.')
    $tip.SetToolTip($grid,'열 제목 사이의 경계선을 끌어 너비를 조절할 수 있습니다. 가로 스크롤로 마지막 열까지 볼 수 있습니다.')
    Update-PathPreview
    Show-Count
}

# DocumentsAndFolders.ps1 기능 포함
$script:CompareRoots=[Collections.Generic.List[string]]::new()
$script:TextFailures=[Collections.Generic.List[object]]::new()
function Get-DocumentFailureMessage($exception) {
    $message=$exception.GetBaseException().Message
    if ($message -match '암호|DRM|배포용') { return '암호나 문서 보호가 설정되어 있어 글 내용을 읽지 못했습니다.' }
    if ($message -match '30초') { return '문서를 읽는 데 시간이 오래 걸려 중단했습니다.' }
    if ($message -match '20MB|4MB|제한 초과|너무 커') { return '문서가 이번 검사에서 읽을 수 있는 크기를 넘어 제외했습니다.' }
    if ($message -match 'OCR|추출 가능한 본문|본문이 없습니다') { return '읽을 수 있는 글이 없습니다. 사진으로 저장된 문서인지 확인해 주세요.' }
    if ($message -match '필터|HRESULT|CLSID|스트림 읽기') { return '이 PC에서 PDF 내용을 읽지 못했습니다. 문서 상태와 PDF 읽기 기능을 담당자에게 확인해 주세요.' }
    if ($message -match '스크립트 실행|서명 정책') { return '기관의 실행 설정 때문에 문서를 읽지 못했습니다. 담당자에게 확인해 주세요.' }
    if ($message -match '버전|BodyText|복합 문서') { return '지원하지 않는 한글 문서이거나 문서가 손상되어 내용을 읽지 못했습니다.' }
    return '문서 내용을 읽지 못했습니다. 문서가 정상적으로 열리는지 확인해 주세요. 자세한 원인은 오류기록.txt에 남겼습니다.'
}
function Stop-PdfWorker {
    if (-not $script:PdfWorker) { return }
    $p=$script:PdfWorker.Process
    $script:PdfWorker=$null
    if (-not $p) { return }
    try { if ($p.Id -gt 0 -and -not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(1000) } } catch { }
    finally { try { $p.Dispose() } catch {} }
}
function Read-PdfWorkerResponse {
    if (-not $script:PdfWorker -or -not $script:PdfWorker.Process) { throw 'PDF 작업 프로세스가 실행되지 않았습니다.' }
    $p=$script:PdfWorker.Process
    $task=$p.StandardOutput.ReadLineAsync()
    $watch=[Diagnostics.Stopwatch]::StartNew()
    while(-not $task.IsCompleted) {
        Pulse 'PDF 문서 내용 읽는 중'
        if($watch.Elapsed.TotalSeconds -gt 20) { throw 'PDF 본문 추출 시간 제한 초과' }
        $exited = $true
        try { $exited = $p.HasExited } catch { $exited = $true }
        if ($exited) { break }
        Start-Sleep -Milliseconds 60
    }
    $line=$task.GetAwaiter().GetResult()
    if(-not $line) { throw 'PDF IFilter가 설치되어 있지 않거나 읽기에 실패했습니다.' }
    return ($line | ConvertFrom-Json)
}
function Start-PdfWorker {
    if($script:PdfWorkerUnavailable) { throw $script:PdfWorkerUnavailable }
    if($script:PdfWorker -and $script:PdfWorker.Process) {
        try { if (-not $script:PdfWorker.Process.HasExited) { return } } catch {}
    }
    Stop-PdfWorker
    $exe=Join-Path $PSHOME 'powershell.exe'
    if (-not [IO.File]::Exists($exe)) { $exe=Join-Path $PSHOME 'pwsh.exe' }
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.FileName=$exe
    $start.Arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -RunPdfWorker' -f $script:EntryScript
    $start.UseShellExecute=$false; $start.CreateNoWindow=$true
    $start.RedirectStandardInput=$true; $start.RedirectStandardOutput=$true; $start.RedirectStandardError=$true
    $start.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $p=[Diagnostics.Process]::new(); $p.StartInfo=$start
    try {
        [void]$p.Start()
        $script:PdfWorker=@{Process=$p;ErrorTask=$p.StandardError.ReadToEndAsync()}
        $ready=Read-PdfWorkerResponse
        if(-not $ready.Ready) { throw $ready.Reason }
        $script:PdfWorker.Pid=$ready.Pid
    } catch [OperationCanceledException] { Stop-PdfWorker; throw }
    catch {
        $script:PdfWorkerUnavailable=$_.Exception.Message
        if(-not $script:PdfWorker) { try { $p.Dispose() } catch {} }
        Stop-PdfWorker; throw
    }
}
function Get-PdfQuickMeta([string]$path) {
    $pages = 0; $streams = 0
    try {
        $rawBytes = [IO.File]::ReadAllBytes($path)
        $latin = [Text.Encoding]::GetEncoding('ISO-8859-1').GetString($rawBytes)
        $pages = [regex]::Matches($latin, '/Type\s*/Page\b(?!s)').Count
        $streams = [regex]::Matches($latin, '\bstream\r?\n').Count
    } catch {}
    return [pscustomobject]@{ Pages=$pages; Streams=$streams }
}
function Read-PdfFallbackText([string]$path) {
    $rawBytes = [IO.File]::ReadAllBytes($path)
    $latin = [Text.Encoding]::GetEncoding('ISO-8859-1').GetString($rawBytes)
    $sb = [Text.StringBuilder]::new()
    $chunks = [Collections.Generic.List[string]]::new()
    # 1) 비압축/FlateDecode 스트림 모두 추출
    $matches = [regex]::Matches($latin, 'stream\r?\n([\s\S]*?)\r?\nendstream')
    foreach ($m in $matches) {
        if ($sb.Length -gt 60000) { break }
        $g = $m.Groups[1]
        $sBytes = New-Object byte[] $g.Length
        [Array]::Copy($rawBytes, $g.Index, $sBytes, 0, $g.Length)
        $decoded = $null
        if ($sBytes.Length -gt 2 -and $sBytes[0] -eq 0x78) {
            try {
                $ms = [IO.MemoryStream]::new($sBytes, 2, $sBytes.Length - 2)
                $ds = [IO.Compression.DeflateStream]::new($ms, [IO.Compression.CompressionMode]::Decompress)
                $out = [IO.MemoryStream]::new()
                $ds.CopyTo($out)
                $decoded = [Text.Encoding]::GetEncoding('ISO-8859-1').GetString($out.ToArray())
                $ds.Dispose(); $ms.Dispose(); $out.Dispose()
            } catch {}
        }
        if (-not $decoded) { $decoded = $g.Value }
        if ($decoded.IndexOf('Tj') -lt 0 -and $decoded.IndexOf('TJ') -lt 0) { continue }
        # 괄호 리터럴 문자열 (...) Tj/TJ 추출
        foreach ($tm in [regex]::Matches($decoded, '\(([^()\\]*(?:\\.[^()\\]*)*)\)')) {
            $t = $tm.Groups[1].Value -replace '\\n', "`n" -replace '\\r', '' -replace '\\t', ' ' -replace '\\([()\\])', '$1'
            if ($t -match '[A-Za-z0-9가-힣]{2,}') { [void]$sb.AppendLine($t.Trim()) }
        }
        # UTF-16BE Hex 문자열 <FEFF...> 추출
        foreach ($hm in [regex]::Matches($decoded, '<([0-9A-Fa-f]{8,})>')) {
            $hex = $hm.Groups[1].Value
            if (($hex.Length % 4) -eq 0 -and $hex.ToUpperInvariant().StartsWith('FEFF')) {
                try {
                    $bLen = ($hex.Length - 4) / 2
                    $ub = New-Object byte[] $bLen
                    for ($i = 0; $i -lt $bLen; $i++) { $ub[$i] = [Convert]::ToByte($hex.Substring(4 + $i * 2, 2), 16) }
                    $ut = [Text.Encoding]::BigEndianUnicode.GetString($ub).Trim()
                    if ($ut.Length -ge 1) { [void]$sb.AppendLine($ut) }
                } catch {}
            }
        }
    }
    return $sb.ToString().Trim()
}
function Read-PdfText([string]$path) {
    $ifilterErr = ''
    try {
        Start-PdfWorker
        try {
            $request=@{Path=$path} | ConvertTo-Json -Compress
            $bytes=[Text.Encoding]::UTF8.GetBytes($request+"`n")
            $inputStream=$script:PdfWorker.Process.StandardInput.BaseStream
            $inputStream.Write($bytes,0,$bytes.Length); $inputStream.Flush()
            $data=Read-PdfWorkerResponse
        } catch { Stop-PdfWorker; throw }
        if($data.Success -and $data.Text) { return [string]$data.Text }
        $ifilterErr = [string]$data.Reason
    } catch {
        $ifilterErr = $_.Exception.Message
    }
    # Windows PDF IFilter가 없거나 실패하면 내장 순수 .NET 스트림 추출기로 폴백
    $fallback = Read-PdfFallbackText $path
    if ($fallback) { return $fallback }
    $meta = Get-PdfQuickMeta $path
    if ($meta.Pages -gt 0) {
        return ("[PDF 텍스트 레이어 미감지 / 스캔 또는 폰트 아웃라인 PDF]`r`n페이지 수: {0}쪽 / 내부 스트림: {1}개" -f $meta.Pages, $meta.Streams)
    }
    throw $(if ($ifilterErr) { $ifilterErr } else { 'PDF 본문을 추출할 수 없습니다. (스캔 이미지 또는 암호화된 PDF)' })
}
function Find-Similar([bool]$content=$false) {
    $script:PdfWorkerUnavailable=$null
    try { Find-SimilarCore $content } finally { Stop-PdfWorker }
}

function Read-PlainDocumentText([string]$path) {
    $encodings=@([Text.UTF8Encoding]::new($false,$true))
    $ansi=[Text.Encoding]::Default
    if($ansi.CodePage -eq 65001) { $ansi=[Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage) }
    $encodings+= $ansi
    foreach($encoding in $encodings) {
        $reader=$null
        try {
            $reader=[IO.StreamReader]::new($path,$encoding,$true)
            $chars=New-Object char[] 20000
            $n=$reader.ReadBlock($chars,0,$chars.Length)
            return [string]::new($chars,0,$n)
        } catch [Text.DecoderFallbackException] { continue }
        finally { if($reader) { $reader.Dispose() } }
    }
    throw '문서의 글자 인코딩을 읽지 못했습니다.'
}
function Read-DocumentText($f) {
    if ($f.Length -gt 20MB) { throw '원본 파일 20MB 제한 초과' }
    switch ($f.Extension.ToLowerInvariant()) {
        '.hwp' {
            if (-not ('OfflineDocumentText' -as [type])) { Add-Type -TypeDefinition $script:NativeTextSource -ErrorAction Stop }
            return [OfflineDocumentText]::ReadHwp($f.FullName)
        }
        '.pdf' { return Read-PdfText $f.FullName }
        default { return Read-OfficeDocumentText $f }
    }
}
function Get-Scan([string]$root) {
    $primary=Get-SingleRootScan $root
    if (-not $primary -or $script:CompareRoots.Count -eq 0) { return $primary }
    $files=[Collections.Generic.List[IO.FileInfo]]::new()
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $primary.Files) { if($seen.Add($f.FullName)) { $files.Add($f) } }
    foreach ($other in $script:CompareRoots) {
        Pulse ('비교 폴더 검사: '+$other)
        $scan=Get-SingleRootScan $other
        if (-not $scan) { return $null }
        foreach ($f in $scan.Files) { if ($seen.Add($f.FullName)) { $files.Add($f) } }
        foreach ($p in $scan.Failed) { $primary.Failed.Add($p) }
        foreach ($p in $scan.ProgDirs) { $primary.ProgDirs.Add($p) }
    }
    $primary.Files=$files; $script:Cache=$primary
    return $primary
}
function Test-ComparisonOnly([string]$path) {
    $full=[IO.Path]::GetFullPath($path).TrimEnd('\')
    foreach($compare in $script:CompareRoots) {
        $root=[IO.Path]::GetFullPath($compare).TrimEnd('\')
        if($full.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $full.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
function Sort-KeepFirst($files,[int]$mode) {
    $ordered=@(Sort-NaturalKeepFirst $files $mode)
    if ($script:CompareRoots.Count -eq 0) { return $ordered }
    # 비교 폴더를 기준으로 먼저 남기고 대상 폴더만 정리합니다.
    foreach ($f in $ordered) { if (Test-ComparisonOnly $f.FullName) { $f } }
    foreach ($f in $ordered) { if (-not (Test-ComparisonOnly $f.FullName)) { $f } }
}
function Show-TextFailures {
    if ($script:TextFailures.Count -eq 0) { Show-Msg '현재 검사에서 제외되거나 읽지 못한 파일이 없습니다.'; return }
    $dialog=[Windows.Forms.Form]::new(); $dialog.Text='제외·읽기 실패 목록'; $dialog.Size='940,520'; $dialog.StartPosition='CenterParent'
    $view=[Windows.Forms.DataGridView]::new(); $view.Dock='Fill'; $view.ReadOnly=$true; $view.AllowUserToAddRows=$false; $view.RowHeadersVisible=$false; $view.AutoSizeColumnsMode='Fill'
    $data=[Data.DataTable]::new(); [void]$data.Columns.Add('파일'); [void]$data.Columns.Add('이유')
    foreach ($item in $script:TextFailures) { [void]$data.Rows.Add($item.Path,$item.Reason) }
    $view.DataSource=$data; $dialog.Controls.Add($view); [void](Show-ModalDialog $dialog); $dialog.Dispose()
}
function Manage-ComparisonFolders {
    $dialog=[Windows.Forms.Form]::new(); $dialog.Text='비교할 폴더 추가'; $dialog.Size='770,420'; $dialog.StartPosition='CenterParent'
    $note=[Windows.Forms.Label]::new(); $note.Text="대상 폴더와 함께 검사할 폴더입니다. 다른 드라이브도 추가할 수 있습니다.`n비교 폴더의 파일은 옮기지 않습니다. 중복이 있으면 비교 폴더의 파일을 남기고 대상 폴더의 사본을 추천합니다."; $note.Dock='Top'; $note.Height=64; $note.Padding='12,10,5,0'
    $list=[Windows.Forms.ListBox]::new(); $list.Dock='Fill'; $list.HorizontalScrollbar=$true
    foreach ($r in $script:CompareRoots) { [void]$list.Items.Add($r) }
    $bar=[Windows.Forms.FlowLayoutPanel]::new(); $bar.Dock='Bottom'; $bar.Height=54; $bar.Padding='10,8,0,0'
    $add=[Windows.Forms.Button]::new(); $add.Text='폴더 추가'; $add.Size='105,32'
    $remove=[Windows.Forms.Button]::new(); $remove.Text='선택 제거'; $remove.Size='105,32'
    $ok=[Windows.Forms.Button]::new(); $ok.Text='적용'; $ok.Size='105,32'; $ok.DialogResult='OK'
    $cancel=[Windows.Forms.Button]::new(); $cancel.Text='취소'; $cancel.Size='105,32'; $cancel.DialogResult='Cancel'
    $add.Add_Click({
        $pick=[Windows.Forms.FolderBrowserDialog]::new()
        if ($pick.ShowDialog($dialog) -eq 'OK' -and -not $list.Items.Contains($pick.SelectedPath)) { [void]$list.Items.Add($pick.SelectedPath) }
        $pick.Dispose()
    })
    $remove.Add_Click({ if ($list.SelectedIndex -ge 0) { $list.Items.RemoveAt($list.SelectedIndex) } })
    $bar.Controls.AddRange(@($add,$remove,$ok,$cancel)); $dialog.Controls.AddRange(@($list,$note,$bar))
    if ((Show-ModalDialog $dialog) -eq 'OK') {
        Reset-SimilaritySession
        $script:CompareRoots.Clear(); foreach($r in $list.Items) { $script:CompareRoots.Add([string]$r) }
        $script:ComparisonButton.Text='비교 폴더 ('+$script:CompareRoots.Count+')'
        $table.Clear(); $script:Cache=$null; $script:References=@{}; Update-Count
        $lblInfo.Text='비교 폴더를 변경했습니다. 추천 검사 또는 유사 문서 검사를 다시 실행하세요. 비교 폴더의 파일은 이동하지 않습니다.'
    }
    $dialog.Dispose()
}
function Initialize-DocumentFolderUX {
    $form.Add_Disposed({ Stop-PdfWorker })

    $script:ComparisonButton=[Windows.Forms.Button]::new(); $script:ComparisonButton.Text='비교 폴더 (0)'; $script:ComparisonButton.Location='1054,9'; $script:ComparisonButton.Size='130,29'
    # 최소 창 너비에서도 대상 폴더 입력과 기능 버튼이 겹치지 않도록 줄입니다.
    $txtRoot.Width=450; $btnBrowse.Left=570; $btnOpenRoot.Left=672; $script:SettingsButton.Left=768; $script:ComparisonButton.Left=884
    $script:ComparisonButton.Add_Click({ Invoke-Safe { Manage-ComparisonFolders } }); $top.Controls.Add($script:ComparisonButton)
    $failures=New-TplButton '제외·읽기 실패 목록' '현재 유사 검사에서 제외되거나 읽지 못한 파일과 이유를 확인합니다.' { Show-TextFailures }
    $left.Controls.Add($failures); $script:LockButtons+=@($script:ComparisonButton,$failures)
    foreach($button in $tplButtons) { if($button.Text -eq '유사 문서 내용') { $tip.SetToolTip($button,'한글·PDF·워드·엑셀·파워포인트의 글 내용을 비교합니다. PDF는 PC에서 읽기 기능을 지원해야 합니다. 사진으로 저장된 문서는 읽지 못합니다.') } }
}

function Assert-QuarantineRoot([string]$root) {
    $full=[IO.Path]::GetFullPath($root)
    if($full.StartsWith('\\')) { throw '네트워크 폴더는 이 기능으로 삭제하지 않습니다. 담당자에게 보관·폐기 방법을 확인해 주세요.' }
    $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($full))
    if(-not $drive.IsReady -or $drive.DriveType -ne [IO.DriveType]::Fixed -or $drive.DriveFormat -ne 'NTFS') { throw '휴지통 관리는 로컬 NTFS 고정 드라이브에서만 지원합니다.' }
    $trash=Join-Path $full $script:TrashName
    [void](Assert-UserPath $trash $full)
    if(Test-ComparisonOnly $trash) { throw '비교 폴더로 지정한 위치는 변경할 수 없습니다.' }
    return $trash
}
function Get-QuarantineSnapshot([string]$root,[string]$path) {
    $trash=Assert-QuarantineRoot $root
    $full=[IO.Path]::GetFullPath($path).TrimEnd('\')
    if(-not [IO.Path]::GetDirectoryName($full).Equals($trash.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)) { throw '삭제예정 폴더 바로 아래에서 선택한 항목만 처리할 수 있습니다.' }
    $records=[Collections.Generic.List[string]]::new()
    $stack=[Collections.Generic.Stack[string]]::new(); $stack.Push($full)
    $files=0L; $bytes=0L; $dirs=0L
    while($stack.Count) {
        Pulse '삭제예정 항목을 확인하는 중'
        $current=$stack.Pop()
        [void](Assert-UserPath $current $root)
        if(Test-ComparisonOnly $current) { throw '항목 안에 비교용으로 보호하는 위치가 있습니다.' }
        $info=Get-Item -LiteralPath $current -Force -ErrorAction Stop
        if($info.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::System)) { throw '연결 경로·시스템 항목은 삭제하지 않습니다.' }
        if($info -is [IO.DirectoryInfo]) {
            $dirs++; $records.Add('D|'+$info.FullName+'|'+$info.LastWriteTimeUtc.Ticks)
            foreach($child in $info.GetFileSystemInfos()) { $stack.Push($child.FullName) }
        } else {
            $files++; $bytes+=$info.Length
            $records.Add('F|'+$info.FullName+'|'+$info.Length+'|'+$info.LastWriteTimeUtc.Ticks)
        }
    }
    $lines=$records.ToArray(); [array]::Sort($lines,[StringComparer]::Ordinal)
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $stamp=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]::Join("`n",$lines)))).Replace('-','') }
    finally { $sha.Dispose() }
    return [pscustomobject]@{Path=$full;Name=[IO.Path]::GetFileName($full);Root=$root;Files=$files;Bytes=$bytes;Folders=$dirs;Stamp=$stamp;CanDelete=$true;Error=''}
}
function Get-QuarantineEntries([string]$root) {
    $trash=Assert-QuarantineRoot $root
    if(-not [IO.Directory]::Exists($trash)) { return }
    foreach($entry in ([IO.DirectoryInfo]::new($trash)).GetFileSystemInfos()) {
        try { Get-QuarantineSnapshot $root $entry.FullName }
        catch [OperationCanceledException] { throw }
        catch { [pscustomobject]@{Path=$entry.FullName;Name=$entry.Name;Root=$root;Files=0L;Bytes=0L;Folders=0L;Stamp='';CanDelete=$false;Error=$_.Exception.Message} }
    }
}
function Send-QuarantineToRecycle([string]$path) {
    if(-not ('SafeRecycle' -as [type])) { Add-Type -TypeDefinition $script:NativeTextSource -ErrorAction Stop }
    $owner=[IntPtr]::Zero
    if($script:PurgeOwner){$owner=[IntPtr]$script:PurgeOwner}
    [SafeRecycle]::Send($path,$owner)
}
function Invoke-QuarantineCleanup([string]$root,$snapshots,[scriptblock]$recycler) {
    $trash=Assert-QuarantineRoot $root
    $logDir=Join-Path $root $script:LogName
    [void](Assert-UserPath $logDir $root); [void][IO.Directory]::CreateDirectory($logDir)
    $log=Join-Path $logDir ('휴지통보내기_'+(Get-Date -Format 'yyyyMMdd_HHmmss_fffffff')+'_'+[guid]::NewGuid().ToString('N')+'.log')
    $done=0; $errors=[Collections.Generic.List[string]]::new()
    foreach($snapshot in $snapshots) {
        if($script:Cancel) { break }
        $id=[guid]::NewGuid().ToString('N')
        try {
            if(-not $snapshot.CanDelete) { throw '확인하지 못한 항목은 삭제하지 않습니다.' }
            $fresh=Get-QuarantineSnapshot $root $snapshot.Path
            if($fresh.Stamp -ne $snapshot.Stamp) { throw '목록 확인 후 내용이 바뀌었습니다. 새로 확인한 뒤 선택해 주세요.' }
            Add-Journal $log @{Id=$id;State='intent';Action='휴지통';Path=$fresh.Path;Files=$fresh.Files;Bytes=$fresh.Bytes;Time=(Get-Date).ToString('o')}
            if($recycler) { [void](& $recycler $fresh.Path) } else { Send-QuarantineToRecycle $fresh.Path }
            if(Test-PathAny $fresh.Path) { throw '항목이 남아 있습니다. 일부 처리되었을 수 있으므로 새로 확인해 주세요.' }
            Add-Journal $log @{Id=$id;State='done';Path=$fresh.Path;Time=(Get-Date).ToString('o')}
            $done++
        } catch [OperationCanceledException] { break }
        catch {
            $message=$snapshot.Path+' : '+$_.Exception.Message; $errors.Add($message)
            try { Add-Journal $log @{Id=$id;State='failed';Path=$snapshot.Path;Error=$_.Exception.Message;Time=(Get-Date).ToString('o')} } catch { Write-ErrLog '폐기 기록 실패' $_.Exception.Message }
        }
    }
    $script:Cache=$null
    if($done -gt 0) { Update-QuarantineHistory $root }
    return [pscustomobject]@{Done=$done;Errors=$errors;Cancelled=$script:Cancel;Log=$log}
}
function Get-QuarantineHistoryPath {
    if($script:QuarantineHistoryFile) { return $script:QuarantineHistoryFile }
    $parent=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'OfflineFileCleaner'
    return (Join-Path $parent 'quarantine-roots.json')
}
function Get-KnownQuarantineRoots {
    $path=Get-QuarantineHistoryPath
    if(-not [IO.File]::Exists($path)) { return }
    try {
        if(([IO.FileInfo]::new($path)).Length -gt 65536) { throw '보관 위치 기록 크기 초과' }
        $data=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8) | ConvertFrom-Json
        @($data | Where-Object { $_ -is [string] -and $_ } | Select-Object -First 100)
    } catch { Write-ErrLog '보관 위치 읽기 실패' $_.Exception.Message }
}
function Update-QuarantineHistory([string]$root) {
    # 화면 없는 엔진 시험에서는 사용자 설정을 쓰지 않습니다. 시험은 별도 기록 경로를 지정합니다.
    if($NoUI -and -not $script:QuarantineHistoryFile) { return }
    try {
        $roots=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach($known in @(Get-KnownQuarantineRoots)) { [void]$roots.Add($known) }
        $trash=Join-Path $root $script:TrashName
        if(-not [IO.Directory]::Exists($trash) -and -not [IO.File]::Exists((Get-QuarantineHistoryPath))) { return }
        if([IO.Directory]::Exists($trash) -and [IO.Directory]::GetFileSystemEntries($trash).Length -gt 0) { [void]$roots.Add([IO.Path]::GetFullPath($root)) }
        else { [void]$roots.Remove([IO.Path]::GetFullPath($root)) }
        $path=Get-QuarantineHistoryPath
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        $values=@($roots | Select-Object -First 100)
        [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $values -Compress),[Text.UTF8Encoding]::new($true))
    } catch { Write-ErrLog '보관 위치 저장 실패' $_.Exception.Message }
}
function Update-QuarantineIndicator {
    if(-not $script:QuarantineNotice) { return }
    $roots=@(Get-KnownQuarantineRoots)
    $script:QuarantineNotice.Text=$(if($roots.Count){'삭제예정 보관 확인 ('+$roots.Count+'곳)'}else{'삭제예정 관리'})
    $script:QuarantineNotice.ToolTipText='이전에 정리한 폴더의 삭제예정 항목을 확인합니다. 자동으로 삭제하지 않습니다.'
}

function Set-QuarantineDialogState($ctx,[bool]$busy) {
    $ctx.Busy=$busy
    foreach($control in @($ctx.Roots,$ctx.List,$ctx.Refresh,$ctx.All,$ctx.None,$ctx.Review)) { $control.Enabled=-not $busy }
    $ctx.Delete.Enabled=(-not $busy -and $ctx.Review.Checked -and $ctx.List.CheckedItems.Count -gt 0)
    $ctx.Close.Text=$(if($busy){'중지'}else{'닫기'})
}
function Update-QuarantineView($ctx) {
    if($ctx.Busy -or -not $ctx.Roots.SelectedItem) { return }
    Set-QuarantineDialogState $ctx $true; Set-Busy $true
    $ctx.List.BeginUpdate()
    try {
        $ctx.List.Items.Clear(); $ctx.Review.Checked=$false
        $entries=@(Get-QuarantineEntries ([string]$ctx.Roots.SelectedItem))
        $bytes=0L; $files=0L; $failed=0
        foreach($entry in $entries) {
            $item=[Windows.Forms.ListViewItem]::new($entry.Name)
            [void]$item.SubItems.Add($entry.Files.ToString('N0'))
            [void]$item.SubItems.Add(($entry.Bytes/1MB).ToString('N1'))
            [void]$item.SubItems.Add($(if($entry.CanDelete){'확인 후 휴지통으로 보낼 수 있습니다.'}else{$entry.Error}))
            $item.Tag=$entry; $item.ToolTipText=$entry.Path+"`n"+$entry.Error
            if(-not $entry.CanDelete){$item.ForeColor=[Drawing.SystemColors]::GrayText; $failed++}
            $files+=$entry.Files; $bytes+=$entry.Bytes; [void]$ctx.List.Items.Add($item)
        }
        $ctx.Info.Text='보관 항목 {0:N0}개 / 파일 {1:N0}개 / {2:N1} MB / 확인 불가 {3}개. 휴지통을 비워야 공간이 확보됩니다.' -f $entries.Count,$files,($bytes/1MB),$failed
    } catch [OperationCanceledException] { $ctx.Info.Text='확인을 중지했습니다. 새로 확인한 뒤 선택해 주세요.' }
    catch { $ctx.Info.Text=$_.Exception.Message }
    finally { $ctx.List.EndUpdate(); Set-Busy $false; Show-Count; Set-QuarantineDialogState $ctx $false; Update-QuarantineIndicator }
}
function Get-QuarantineWarning([string]$root,$snapshots) {
    $files=0L; $bytes=0L
    foreach($entry in $snapshots){$files+=$entry.Files; $bytes+=$entry.Bytes}
    return "선택한 보관 항목 {0:N0}개(파일 {1:N0}개, {2:N1} MB)를 Windows 휴지통으로 보냅니다.`n`n위치: {3}`n`n이후에는 도우미의 [마지막 이동 되돌리기]로 복구할 수 없습니다. 필요한 파일은 먼저 되돌려 주세요.`n기관의 기록물 보존·폐기 기준을 확인하셨습니까?`n`n휴지통을 비워야 디스크 공간이 확보됩니다. 휴지통을 비운 뒤에는 복구가 어렵습니다.`n`n계속하시겠습니까?" -f $snapshots.Count,$files,($bytes/1MB),(Join-Path $root $script:TrashName)
}
function Confirm-QuarantineCleanup($ctx,[string]$warning) {
    $answer=[Windows.Forms.MessageBox]::Show($ctx.Dialog,$warning,'삭제 전 확인',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Warning,[Windows.Forms.MessageBoxDefaultButton]::Button2)
    return ($answer -eq [Windows.Forms.DialogResult]::Yes)
}
function Start-QuarantineCleanupFromDialog($ctx) {
    if($ctx.Busy -or -not $ctx.Review.Checked){return}
    $snapshots=@($ctx.List.CheckedItems | ForEach-Object {$_.Tag} | Where-Object {$_.CanDelete})
    if(-not $snapshots.Count){return}
    $root=[string]$ctx.Roots.SelectedItem
    $warning=Get-QuarantineWarning $root $snapshots
    if(-not (Confirm-QuarantineCleanup $ctx $warning)){return}
    Set-QuarantineDialogState $ctx $true; Set-Busy $true
    try {
        $script:PurgeOwner=$ctx.Dialog.Handle
        $result=Invoke-QuarantineCleanup $root $snapshots
        $message='휴지통으로 보낸 항목 {0}개 / 실패 {1}개.' -f $result.Done,$result.Errors.Count
        if($result.Cancelled){$message+="`n작업을 중지했습니다."}
        if($result.Errors.Count){$message+="`n"+$result.Errors[0]}
        $message+="`n`n휴지통을 비워야 공간이 확보됩니다.`n기록: "+$result.Log
    } catch { $message='처리하지 못했습니다: '+$_.Exception.Message }
    finally { $script:PurgeOwner=[IntPtr]::Zero; Set-Busy $false; Show-Count; Set-QuarantineDialogState $ctx $false }
    Update-QuarantineView $ctx
    [void][Windows.Forms.MessageBox]::Show($ctx.Dialog,$message,'삭제예정 관리','OK','Information')
}
function New-QuarantineDialog([string[]]$roots) {
    $dialog=[Windows.Forms.Form]::new(); $dialog.Text='삭제예정 관리'
    $dialog.Size='980,580'; $dialog.MinimumSize='840,480'; $dialog.StartPosition='CenterScreen'; $dialog.Font = if ($form -and $form.Font) { $form.Font } else { [Drawing.Font]::new('Malgun Gothic', 9) }
    $topArea=[Windows.Forms.Panel]::new(); $topArea.Dock='Top'; $topArea.Height=88; $topArea.Padding='12,8,12,4'
    $intro=[Windows.Forms.Label]::new(); $intro.Text='정리 후 보관 중인 항목입니다. 필요한 파일은 먼저 되돌리고, 더 이상 필요 없는 항목만 선택하세요.'; $intro.Dock='Top'; $intro.Height=32
    $rootLine=[Windows.Forms.Panel]::new(); $rootLine.Dock='Top'; $rootLine.Height=32
    $rootLabel=[Windows.Forms.Label]::new(); $rootLabel.Text='보관 위치'; $rootLabel.Dock='Left'; $rootLabel.Width=88; $rootLabel.TextAlign='MiddleLeft'
    $rootBox=[Windows.Forms.ComboBox]::new(); $rootBox.Dock='Fill'; $rootBox.DropDownStyle='DropDownList'; $rootBox.DropDownWidth=850
    foreach($root in $roots){[void]$rootBox.Items.Add($root)}
    if($rootBox.Items.Count){$rootBox.SelectedIndex=0}
    $rootLine.Controls.Add($rootBox); $rootLine.Controls.Add($rootLabel)
    $topArea.Controls.Add($rootLine); $topArea.Controls.Add($intro)
    $list=[Windows.Forms.ListView]::new(); $list.Dock='Fill'; $list.View='Details'; $list.CheckBoxes=$true; $list.FullRowSelect=$true; $list.HideSelection=$false; $list.GridLines=$true; $list.ShowItemToolTips=$true
    [void]$list.Columns.Add('보관 항목',270); [void]$list.Columns.Add('파일 수',85); [void]$list.Columns.Add('크기(MB)',100); [void]$list.Columns.Add('안내',460)
    $info=[Windows.Forms.Label]::new(); $info.Dock='Bottom'; $info.Height=34; $info.Padding='12,8,8,0'; $info.Text='보관 중인 항목을 확인합니다.'
    $bottomArea=[Windows.Forms.Panel]::new(); $bottomArea.Dock='Bottom'; $bottomArea.Height=108
    $review=[Windows.Forms.CheckBox]::new(); $review.Text='필요한 자료를 확인했으며 기관의 보존·폐기 기준을 확인했습니다.'; $review.Dock='Top'; $review.Height=38; $review.Padding='12,0,0,0'
    $bar=[Windows.Forms.FlowLayoutPanel]::new(); $bar.Dock='Bottom'; $bar.Height=54; $bar.Padding='10,8,0,0'
    $all=[Windows.Forms.Button]::new(); $all.Text='전체 선택'; $all.Size='95,32'
    $none=[Windows.Forms.Button]::new(); $none.Text='선택 해제'; $none.Size='95,32'
    $refresh=[Windows.Forms.Button]::new(); $refresh.Text='새로 확인'; $refresh.Size='95,32'
    $delete=[Windows.Forms.Button]::new(); $delete.Text='선택 항목 휴지통으로'; $delete.Size='185,32'; $delete.Enabled=$false
    $close=[Windows.Forms.Button]::new(); $close.Text='닫기'; $close.Size='95,32'
    $bar.Controls.AddRange(@($all,$none,$refresh,$delete,$close)); $bottomArea.Controls.Add($review); $bottomArea.Controls.Add($bar)
    $ctx=[pscustomobject]@{Dialog=$dialog;Roots=$rootBox;List=$list;Info=$info;Review=$review;All=$all;None=$none;Refresh=$refresh;Delete=$delete;Close=$close;Busy=$false}
    $dialog.Tag=$ctx; $dialog.CancelButton=$close
    $list.Add_ItemCheck({param($sender,$e) if($sender.Items[$e.Index].Tag -and -not $sender.Items[$e.Index].Tag.CanDelete){$e.NewValue=[Windows.Forms.CheckState]::Unchecked}})
    $list.Add_ItemChecked({param($sender,$e) $ctx=$sender.FindForm().Tag; $ctx.Delete.Enabled=(-not $ctx.Busy -and $ctx.Review.Checked -and $sender.CheckedItems.Count -gt 0)})
    $review.Add_CheckedChanged({param($sender,$e) $ctx=$sender.FindForm().Tag; $ctx.Delete.Enabled=(-not $ctx.Busy -and $sender.Checked -and $ctx.List.CheckedItems.Count -gt 0)})
    $all.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag; if(-not $ctx.Busy){foreach($item in $ctx.List.Items){if($item.Tag.CanDelete){$item.Checked=$true}}}})
    $none.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag; if(-not $ctx.Busy){foreach($item in $ctx.List.Items){$item.Checked=$false}}})
    $refresh.Add_Click({param($sender,$e) Update-QuarantineView $sender.FindForm().Tag})
    $rootBox.Add_SelectedIndexChanged({param($sender,$e) $ctx=$sender.FindForm().Tag; if(-not $ctx.Busy){Update-QuarantineView $ctx}})
    $delete.Add_Click({param($sender,$e) Start-QuarantineCleanupFromDialog $sender.FindForm().Tag})
    $close.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag; if($ctx.Busy){$script:Cancel=$true}else{$ctx.Dialog.Close()}})
    $dialog.Add_Shown({param($sender,$e) Update-QuarantineView $sender.Tag})
    $dialog.Add_FormClosing({param($sender,$e) if($sender.Tag.Busy){$script:Cancel=$true; $e.Cancel=$true}})
    $dialog.Controls.Add($list); $dialog.Controls.Add($info); $dialog.Controls.Add($bottomArea); $dialog.Controls.Add($topArea)
    return $dialog
}
function Show-QuarantineManager {
    $root=Get-Root; if(-not $root){return}
    $roots=[Collections.Generic.List[string]]::new()
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($known in @(Get-KnownQuarantineRoots)) { if($seen.Add($known)){$roots.Add($known)} }
    if($seen.Add($root)){$roots.Add($root)}
    $dialog=New-QuarantineDialog $roots.ToArray()
    try{[void](Show-ModalDialog $dialog)}finally{$dialog.Dispose();Update-QuarantineIndicator}
}
function Initialize-CleanupUX {
    if(-not [Windows.Forms.SystemInformation]::HighContrast) {
        $btnTrash.FlatStyle='Flat'; $btnTrash.UseVisualStyleBackColor=$false
        $btnTrash.BackColor=[Drawing.Color]::FromArgb(46,109,71); $btnTrash.ForeColor=[Drawing.Color]::White
        $btnTrash.FlatAppearance.BorderColor=[Drawing.Color]::FromArgb(35,83,55)
        $btnTrash.FlatAppearance.MouseOverBackColor=[Drawing.Color]::FromArgb(55,131,85)
        $btnTrash.FlatAppearance.MouseDownBackColor=[Drawing.Color]::FromArgb(35,83,55)
        $btnTrash.Add_EnabledChanged({param($sender,$e)
            if($sender.Enabled){$sender.BackColor=[Drawing.Color]::FromArgb(46,109,71);$sender.ForeColor=[Drawing.Color]::White;$sender.FlatAppearance.BorderColor=[Drawing.Color]::FromArgb(35,83,55)}
            else{$sender.BackColor=[Drawing.SystemColors]::Control;$sender.ForeColor=[Drawing.SystemColors]::GrayText;$sender.FlatAppearance.BorderColor=[Drawing.SystemColors]::ControlDark}
        })
        if(-not $btnTrash.Enabled){$btnTrash.BackColor=[Drawing.SystemColors]::Control;$btnTrash.ForeColor=[Drawing.SystemColors]::GrayText;$btnTrash.FlatAppearance.BorderColor=[Drawing.SystemColors]::ControlDark}
    }
    $btnBin.Text='삭제예정 관리'; $btnBin.Width=160; $btnBin.Tag={Show-QuarantineManager}
    $tip.SetToolTip($btnBin,'이전에 정리한 항목을 확인하고, 경고·확인 후 선택한 항목만 휴지통으로 보냅니다.')
    $script:QuarantineNotice=[Windows.Forms.ToolStripStatusLabel]::new()
    $script:QuarantineNotice.Text='삭제예정 관리'; $script:QuarantineNotice.IsLink=$true
    $script:QuarantineNotice.Add_Click({Invoke-Safe {Show-QuarantineManager}})
    [void]$status.Items.Insert(($status.Items.Count-1),$script:QuarantineNotice)
    $form.WindowState=[Windows.Forms.FormWindowState]::Maximized
    $form.Add_Shown({
        $form.WindowState=[Windows.Forms.FormWindowState]::Maximized; $form.Activate()
        try{if(-not $txtRoot.Text.StartsWith('\\') -and [IO.Directory]::Exists($txtRoot.Text)){Update-QuarantineHistory $txtRoot.Text}}catch{}
        Update-QuarantineIndicator
    })
    $txtRoot.Add_TextChanged({
        if(-not $script:Busy){
            try{if(-not $txtRoot.Text.StartsWith('\\') -and [IO.Directory]::Exists($txtRoot.Text)){Update-QuarantineHistory $txtRoot.Text}}catch{}
            Update-QuarantineIndicator
        }
    })
    Show-Count
}

# 파일 수를 자르지 않고 디스크 작업 저장소에 전체 후보를 보관합니다.
$script:SimilaritySession=$null
function Reset-SimilaritySession {
    if($script:SimilaritySession) {
        try { $script:SimilaritySession.Store.Dispose() } catch { Write-ErrLog '유사 검사 임시 파일 정리' $_.Exception.Message }
        $script:SimilaritySession=$null
    }
    Update-SimilarityPager
}
function Get-SimilaritySummary {
    $s=$script:SimilaritySession
    if(-not $s) { return '' }
    $remaining=$s.Files.Count-$s.Next
    $state='대상 검사 끝남'
    if($remaining -gt 0 -or $s.StopReason) { $state='일부만 검사함' }
    elseif($s.Skipped -gt 0 -or $s.FailedFolders -gt 0) { $state='검사 끝남 · 제외/읽기 실패 있음' }
    return ('{0} | 대상 {1:N0}개 · 비교 {2:N0}개 · 제외/읽기 실패 {3:N0}개 · 미검사 {4:N0}개 · 형식 제외 {7:N0}개 · 폴더 읽기 실패 {5:N0}개 | 남은 후보 {6:N0}쌍' -f $state,$s.Files.Count,$s.Store.DocumentCount,$s.Skipped,$remaining,$s.FailedFolders,$s.Store.PairCount,[int]$s.OtherFormats)
}
function Update-SimilarityPager {
    if(-not $script:SimilarityBar) { return }
    $s=$script:SimilaritySession
    $script:SimilarityBar.Visible=($null -ne $s)
    if(-not $s) { return }
    $pages=[Math]::Max(1,[Math]::Ceiling($s.Store.PairCount/500.0))
    $script:SimilarityPageLabel.Text='유사 후보 {0:N0}쌍 · {1:N0} / {2:N0}쪽 · 선택/정리는 현재 쪽만 적용' -f $s.Store.PairCount,($s.Page+1),$pages
    $script:SimilarityPrev.Enabled=(-not $script:Busy -and $s.Page -gt 0)
    $script:SimilarityNext.Enabled=(-not $script:Busy -and ($s.Page+1) -lt $pages)
    $script:SimilarityResume.Enabled=(-not $script:Busy -and $s.Next -lt $s.Files.Count)
    $script:SimilarityExport.Enabled=(-not $script:Busy -and $s.Store.PairCount -gt 0)
}
function Add-SimilarityMatchRow($match,$doc) {
    $path=$doc.Path; $note='비슷한 정도 {0:P0} / 같은 파일인지 직접 확인해 주세요.' -f $match.Score
    if(Test-ComparisonOnly $path) { $note='남김 - 비교용 폴더의 파일입니다. / '+$note }
    [void]$table.Rows.Add($false,('유사 #'+$match.Id),[IO.Path]::GetFileName($path),[IO.Path]::GetDirectoryName($path),[Math]::Round($doc.Bytes/1MB,2),$doc.Bytes,[datetime]::new($doc.Ticks),$note,'',$path)
}
function Show-SimilarityPage([int]$page=0) {
    $s=$script:SimilaritySession; if(-not $s) { return }
    $s.Page=[Math]::Max(0,[Math]::Min($page,[Math]::Max(0,[Math]::Ceiling($s.Store.PairCount/500.0)-1)))
    Save-GridColumnWidths; $script:ColumnSizingReady=$false
    $grid.DataSource=$null; $table.Clear(); $table.BeginLoadData()
    try {
        foreach($pair in $s.Store.Page(([long]$s.Page*500),500)) {
            Add-SimilarityMatchRow $pair $pair.Left; Add-SimilarityMatchRow $pair $pair.Right
        }
    } finally { $table.EndLoadData(); $grid.DataSource=$table }
    Format-Grid; Update-Count; Update-SimilarityPager
}
function Switch-SimilarityPage([int]$delta) {
    [void]$grid.EndEdit(); Update-Count
    if($script:SelCount -gt 0) { Show-Msg '현재 쪽에서 선택한 항목을 먼저 정리하거나 선택을 해제해 주세요. 쪽을 바꾸면 선택은 유지되지 않습니다.'; return }
    Show-SimilarityPage ($script:SimilaritySession.Page+$delta)
}
function Get-PhotoFingerprint($f) {
    if($f.Length -gt 20MB) { throw '사진 파일 20MB 제한 초과' }
    $stream=$null; $img=$null; $bmp=$null; $g=$null
    try {
        $stream=[IO.File]::Open($f.FullName,'Open','Read','Read'); $img=[Drawing.Image]::FromStream($stream,$false,$false)
        if([long]$img.Width*$img.Height -gt 40000000) { throw '사진 4천만 화소 제한 초과' }
        $bmp=[Drawing.Bitmap]::new(9,8); $g=[Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode='HighQualityBicubic'; $g.PixelOffsetMode='HighQuality'; $g.CompositingQuality='HighQuality'
        $g.Clear([Drawing.Color]::White); $g.DrawImage($img,0,0,9,8)
        $bits=[Text.StringBuilder]::new()
        for($y=0;$y -lt 8;$y++) { for($x=0;$x -lt 8;$x++) {
            $a=$bmp.GetPixel($x,$y); $b=$bmp.GetPixel($x+1,$y)
            [void]$bits.Append([int]((299*$a.R+587*$a.G+114*$a.B) -gt (299*$b.R+587*$b.G+114*$b.B)))
        } }
        return [Convert]::ToUInt64($bits.ToString(),2)
    } finally { if($g){$g.Dispose()};if($bmp){$bmp.Dispose()};if($img){$img.Dispose()};if($stream){$stream.Dispose()} }
}
function Invoke-SimilarityScan {
    $s=$script:SimilaritySession; if(-not $s) { return }
    Set-Busy $true; $s.StopReason=''
    $cancel=[Func[bool]]{ if($script:PulseWatch.ElapsedMilliseconds -ge 120) { [Windows.Forms.Application]::DoEvents(); $script:PulseWatch.Restart() }; return $script:Cancel }
    try {
        while($s.Next -lt $s.Files.Count) {
            Pulse ('{0}: {1:N0} / {2:N0}개 · 후보 {3:N0}쌍' -f $s.Title,$s.Next,$s.Files.Count,$s.Store.PairCount)
            if($s.Next % 64 -eq 0) {
                $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($s.Store.WorkPath))
                if($drive.AvailableFreeSpace -lt 64MB) { throw '임시 저장소의 여유 공간이 64MB 미만입니다. 공간을 확보한 후 [남은 파일 검사]를 누르세요.' }
            }
            $f=$s.Files[$s.Next]; $text=$null; $hash=[uint64]0
            # 읽기 실패만 파일 제외로 처리합니다. 저장소 오류는 검사를 멈추고 미검사 수를 남깁니다.
            try {
                switch($s.Mode) {
                    'Photo' { $hash=Get-PhotoFingerprint $f }
                    'Content' { $text=Read-DocumentText $f; if(-not $text -or $text.Trim().Length -lt 30) { throw '읽을 수 있는 글이 30자보다 적습니다. 사진 PDF·암호 문서는 비교할 수 없습니다.' } }
                    'Name' { $text=Get-NormalName $f; if($text.Length -lt 3) { throw '비교할 이름이 3자보다 짧습니다.' } }
                }
            } catch {
                if($script:Cancel -or $_.Exception -is [OperationCanceledException]) { throw }
                $s.Skipped++; $s.Next++
                $script:TextFailures.Add([pscustomobject]@{Path=$f.FullName;Reason=(Get-DocumentFailureMessage $_.Exception)})
                continue
            }
            if($s.Mode -eq 'Photo') { $s.Store.AddImage($f.FullName,$f.Length,$f.LastWriteTime.Ticks,$hash,$cancel) }
            else {
                $kind='C'; if($s.Mode -eq 'Name') { $kind='N'+$f.Extension.ToLowerInvariant() }
                $s.Store.AddText($f.FullName,$f.Length,$f.LastWriteTime.Ticks,$kind,$text,$cancel)
            }
            $s.Next++
        }
    } catch {
        $s.StopReason=$_.Exception.Message
        if(-not $script:Cancel) { Write-ErrLog '유사 검사 중단' $_.Exception.ToString() }
    } finally {
        Stop-PdfWorker
        try { $table.EndLoadData() } catch {}
        Set-Busy $false
        Show-SimilarityPage $s.Page
        $summary=Get-SimilaritySummary
        $lblInfo.Text=$summary+"`n"+$s.Description
        Set-Status $summary
        if($s.StopReason) { Show-Msg ($summary+"`n`n중단 이유: "+$s.StopReason+"`n현재까지 찾은 결과입니다. [남은 파일 검사]로 계속할 수 있습니다.") 'Warning' }
    }
}
function Start-FullSimilarity([string]$mode) {
    $title='유사 이름'; $description='파일 이름을 비교합니다. 내용이 같다는 뜻은 아닙니다.'
    if($mode -eq 'Content') { $title='유사 문서 내용'; $description='지원 문서의 앞 2만 글자를 비교합니다. 원본 20MB·내부 자료 4MB 초과, 사진 PDF·암호 문서는 제외될 수 있습니다.' }
    if($mode -eq 'Photo') { $title='유사 사진'; $description='사진의 전체 모습을 비교합니다. 파일 20MB·4천만 화소 초과는 제외합니다. 회전·크롭·HEIC는 지원하지 않습니다.' }
    $ctx=Start-Template $title $description; if(-not $ctx) { return }
    $files=@($ctx.Scan.Files)
    if($mode -eq 'Content') { $files=@($files | Where-Object { $_.Extension.ToLowerInvariant() -in @('.txt','.csv','.docx','.xlsx','.pptx','.hwpx','.hwp','.pdf') }) }
    if($mode -eq 'Photo') { $files=@($files | Where-Object { $_.Extension.ToLowerInvariant() -in @('.jpg','.jpeg','.png','.bmp','.gif','.tif','.tiff') }) }
    try {
        if(-not ('LocalSimilarityStore' -as [type])) { Add-Type -TypeDefinition $script:NativeTextSource -ErrorAction Stop }
        $store=[LocalSimilarityStore]::new()
        $script:SimilaritySession=@{Store=$store;Files=$files;Next=0;Skipped=0;Page=0;Mode=$mode;Title=$title;Description=$description;Root=$ctx.Root;StopReason='';FailedFolders=$ctx.Scan.Failed.Count;OtherFormats=($ctx.Scan.Files.Count-$files.Count)}
        $script:TextFailures.Clear()
        Invoke-SimilarityScan
    } catch { End-Template '유사 검사를 시작하지 못했습니다. 검사 완료가 아닙니다.'; throw }
}
function Find-SimilarCore([bool]$content=$false) { if($content){Start-FullSimilarity 'Content'}else{Start-FullSimilarity 'Name'} }
function Find-SimilarImages { Start-FullSimilarity 'Photo' }
function Resume-SimilarityScan {
    [void]$grid.EndEdit(); Update-Count
    if($script:SelCount -gt 0) { Show-Msg '선택한 항목을 정리하거나 선택을 해제한 뒤 계속 검사해 주세요.'; return }
    if((Get-Root) -ne $script:SimilaritySession.Root) { Show-Msg '대상 폴더가 바뀌었습니다. 해당 찾기 버튼으로 새로 검사해 주세요.'; return }
    Invoke-SimilarityScan
}
function Export-AllSimilarity {
    $dlg=[Windows.Forms.SaveFileDialog]::new();$dlg.Filter='CSV 파일 (엑셀에서 열림)|*.csv';$dlg.FileName='유사후보_전체.csv'
    if((Show-ModalDialog $dlg) -ne 'OK') { $dlg.Dispose(); return }
    $path=$dlg.FileName; $dlg.Dispose(); Set-Busy $true
    try {
        & {
            for($offset=0L;$offset -lt $script:SimilaritySession.Store.PairCount;$offset+=500) {
                Pulse '전체 유사 후보 목록 저장 중'
                foreach($pair in $script:SimilaritySession.Store.Page($offset,500)) {
                    foreach($doc in @($pair.Left,$pair.Right)) { [pscustomobject]@{'그룹'=$pair.Id;'전체경로'=$doc.Path;'크기(바이트)'=$doc.Bytes;'수정일'=[datetime]::new($doc.Ticks);'비슷한 정도'=$pair.Score} }
                }
            }
        } | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
        Show-Msg ('현재까지 찾은 전체 후보 목록을 저장했습니다. 검사 상태: '+(Get-SimilaritySummary))
    } catch { Show-Msg ('저장이 끝나지 않았습니다. 생성된 CSV는 일부 목록일 수 있습니다: '+$_.Exception.Message) 'Warning' }
    finally { Set-Busy $false; Update-SimilarityPager }
}
function Initialize-SimilarityUX {
    $lblInfo.Height=64
    $script:SimilarityBar=[Windows.Forms.FlowLayoutPanel]::new();$script:SimilarityBar.Dock='Top';$script:SimilarityBar.Height=36;$script:SimilarityBar.Padding='12,3,0,0';$script:SimilarityBar.WrapContents=$false
    $script:SimilarityPrev=[Windows.Forms.Button]::new();$script:SimilarityPrev.Text='이전 쪽';$script:SimilarityPrev.Width=75;$script:SimilarityPrev.Add_Click({Invoke-Safe {Switch-SimilarityPage -1}})
    $script:SimilarityNext=[Windows.Forms.Button]::new();$script:SimilarityNext.Text='다음 쪽';$script:SimilarityNext.Width=75;$script:SimilarityNext.Add_Click({Invoke-Safe {Switch-SimilarityPage 1}})
    $script:SimilarityResume=[Windows.Forms.Button]::new();$script:SimilarityResume.Text='남은 파일 검사';$script:SimilarityResume.Width=120;$script:SimilarityResume.Add_Click({Invoke-Safe {Resume-SimilarityScan}})
    $script:SimilarityExport=[Windows.Forms.Button]::new();$script:SimilarityExport.Text='전체 후보 저장';$script:SimilarityExport.Width=120;$script:SimilarityExport.Add_Click({Invoke-Safe {Export-AllSimilarity}})
    $script:SimilarityPageLabel=[Windows.Forms.Label]::new();$script:SimilarityPageLabel.AutoSize=$true;$script:SimilarityPageLabel.Padding='8,5,0,0'
    $script:SimilarityBar.Controls.AddRange(@($script:SimilarityPrev,$script:SimilarityNext,$script:SimilarityResume,$script:SimilarityExport,$script:SimilarityPageLabel))
    $form.Controls.Add($script:SimilarityBar);$form.Controls.SetChildIndex($script:SimilarityBar,$form.Controls.GetChildIndex($lblInfo))
    $script:LockButtons+=@($script:SimilarityPrev,$script:SimilarityNext,$script:SimilarityResume,$script:SimilarityExport)
    $form.Add_FormClosed({Reset-SimilaritySession})
    Update-SimilarityPager
}

# 업그레이드 전 자료 백업: 원본 변경 없이 새 작업 폴더에 복사하고 내용을 확인합니다.
$script:BackupCancel=$false
$script:BackupUi=$null
function Backup-Pulse([string]$message) {
    if($script:BackupUi -and $script:PulseWatch.ElapsedMilliseconds -ge 120) {
        $script:BackupUi.Progress.Text=$message
        [Windows.Forms.Application]::DoEvents();$script:PulseWatch.Restart()
    }
    if($script:BackupCancel -or $script:Cancel) { throw [OperationCanceledException]::new('사용자가 백업을 중지했습니다.') }
}
function Get-BackupLocalPath([string]$path) {
    if([string]::IsNullOrWhiteSpace($path)) { throw '폴더를 지정해 주세요.' }
    $full=[IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($path.Trim().Trim('"')))
    if($full -notmatch '^[A-Za-z]:\\') { throw '이 백업 기능은 로컬 드라이브 경로만 지원합니다. 웹하드는 안내문의 기관 절차를 이용하세요.' }
    $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($full))
    if($drive.DriveType -notin @([IO.DriveType]::Fixed,[IO.DriveType]::Removable) -or -not $drive.IsReady) { throw '사용 가능한 로컬 드라이브가 아닙니다.' }
    return $full.TrimEnd('\')
}
function Test-BackupWithin([string]$path,[string]$root) {
    return $path.TrimEnd('\').Equals($root.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase) -or $path.StartsWith($root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)
}
function Assert-BackupNoLinks([string]$path) {
    $walk=$path
    while($walk) {
        if([IO.File]::Exists($walk) -or [IO.Directory]::Exists($walk)) {
            $attrs=[IO.File]::GetAttributes($walk)
            if($attrs -band [IO.FileAttributes]::ReparsePoint) { throw '연결 경로·클라우드 자리표시자는 자동 백업하지 않습니다. 실제 원본 폴더를 확인하세요.' }
            if([long]$attrs -band 0x401000) { throw '오프라인·온라인 전용 파일은 먼저 원본을 사용할 수 있는 상태로 준비해 주세요.' }
        }
        $walk=[IO.Path]::GetDirectoryName($walk)
    }
}
function Assert-BackupBase([string]$path) {
    $full=Get-BackupLocalPath $path
    if([IO.Path]::GetPathRoot($full).Equals([IO.Path]::GetPathRoot($env:SystemRoot),[StringComparison]::OrdinalIgnoreCase)) { throw 'Windows가 설치된 드라이브에는 백업을 만들지 않습니다. D:\백업폴더 또는 기관이 허용한 별도 로컬 드라이브를 지정하세요. D:가 없으면 기관 웹하드·네트워크 백업 절차를 이용하세요.' }
    if($full.Length -le 3) { throw '드라이브 바로 아래에 백업폴더를 만들어 지정해 주세요.' }
    Assert-BackupNoLinks $full
    return $full
}
function Assert-BackupSource([string]$path,[string]$base) {
    $full=Get-BackupLocalPath $path
    if($full.Length -le 3) { throw '드라이브 전체가 아닌 자료 폴더를 추가하세요.' }
    foreach($system in @($env:SystemRoot,$env:ProgramFiles,${env:ProgramFiles(x86)})) {
        if($system -and (Test-BackupWithin $full $system)) { throw 'Windows·설치 프로그램 폴더는 자료 백업 대상이 아닙니다.' }
    }
    if((Test-BackupWithin $full $base) -or (Test-BackupWithin $base $full)) { throw '백업 저장 폴더와 대상 폴더가 겹칩니다. 서로 분리된 폴더를 지정하세요.' }
    Assert-BackupNoLinks $full
    return $full
}
function Get-BackupRelativePath([string]$path) {
    $full=[IO.Path]::GetFullPath($path)
    if($full -notmatch '^[A-Za-z]:\\' -or $full.Length -le 3) { throw '지원하지 않는 원본 경로입니다.' }
    return $full.Substring(0,1).ToUpperInvariant()+'\'+$full.Substring(3)
}
function Get-BackupDestination([string]$job,[string]$source) {
    $dest=[IO.Path]::GetFullPath((Join-Path $job (Get-BackupRelativePath $source)))
    if(-not (Test-BackupWithin $dest $job) -or $dest.Equals($job,[StringComparison]::OrdinalIgnoreCase)) { throw '백업 폴더 밖의 경로입니다.' }
    Assert-BackupNoLinks $dest
    return $dest
}
function Resolve-BackupShortcut([string]$path) {
    $shell=$null;$shortcut=$null
    try {
        $shell=New-Object -ComObject WScript.Shell
        $shortcut=$shell.CreateShortcut($path)
        return [Environment]::ExpandEnvironmentVariables([string]$shortcut.TargetPath)
    } finally { if($shortcut){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)};if($shell){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)} }
}
function New-BackupPlan($sources,[string]$base) {
    $plan=@{Files=[Collections.Generic.List[object]]::new();Dirs=[Collections.Generic.List[string]]::new();Issues=[Collections.Generic.List[object]]::new();Links=[Collections.Generic.List[object]]::new();Bytes=0L;Sources=@($sources)}
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $stack=[Collections.Generic.Stack[string]]::new()
    foreach($source in $sources) { $stack.Push([string]$source) }
    while($stack.Count -gt 0) {
        $path=$stack.Pop()
        Backup-Pulse ('백업 대상 확인 중 · 파일 {0:N0}개 · {1:N1} GB' -f $plan.Files.Count,($plan.Bytes/1GB))
        try {
            $path=Assert-BackupSource $path $base
            if(-not $seen.Add($path)) { continue }
            $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if($item.Attributes -band [IO.FileAttributes]::System) { throw '시스템 항목은 자료 백업에서 제외합니다.' }
            if($item -is [IO.DirectoryInfo]) {
                $plan.Dirs.Add($path)
                foreach($child in $item.GetFileSystemInfos()) { $stack.Push($child.FullName) }
            } else {
                $plan.Files.Add([pscustomobject]@{Path=$path;Bytes=$item.Length;Ticks=$item.LastWriteTimeUtc.Ticks})
                $plan.Bytes+=$item.Length
                if($item.Extension -ieq '.lnk') {
                    try {
                        $target=Resolve-BackupShortcut $path
                        if(-not $target) { throw '바로가기의 실제 원본 위치를 읽지 못했습니다.' }
                        $target=Assert-BackupSource $target $base
                        if([IO.Path]::GetExtension($target) -in @('.exe','.com','.bat','.cmd','.msi','.ps1','.vbs','.wsf','.lnk')) { throw '프로그램·명령·다른 바로가기를 가리킵니다. 재설치 또는 원본 자료 위치를 확인하세요.' }
                        if(-not [IO.File]::Exists($target) -and -not [IO.Directory]::Exists($target)) { throw '바로가기 원본이 없습니다.' }
                        $plan.Links.Add([pscustomobject]@{Path=$path;Target=$target});$stack.Push($target)
                    } catch { $plan.Issues.Add([pscustomobject]@{Path=$path;Reason=('바로가기는 복사하지만 원본 확인 필요: '+$_.Exception.Message)}) }
                }
            }
        } catch [OperationCanceledException] { throw }
        catch { $plan.Issues.Add([pscustomobject]@{Path=$path;Reason=$_.Exception.Message}) }
    }
    return $plan
}
function Get-BackupFileHash([string]$path) {
    $stream=$null;$sha=[Security.Cryptography.SHA256]::Create()
    try {
        $stream=[IO.File]::Open($path,'Open','Read','Read');$buffer=New-Object byte[] 1MB
        while(($n=$stream.Read($buffer,0,$buffer.Length)) -gt 0) { Backup-Pulse '백업 사본의 내용을 확인하는 중';[void]$sha.TransformBlock($buffer,0,$n,$buffer,0) }
        [void]$sha.TransformFinalBlock([byte[]]@(),0,0)
        return [BitConverter]::ToString($sha.Hash).Replace('-','')
    } finally { if($stream){$stream.Dispose()};$sha.Dispose() }
}
function Copy-VerifiedBackupFile($item,[string]$job) {
    Assert-BackupNoLinks $item.Path
    $dest=Get-BackupDestination $job $item.Path
    $parent=[IO.Path]::GetDirectoryName($dest);[void][IO.Directory]::CreateDirectory($parent)
    Assert-BackupNoLinks $parent
    if([IO.File]::Exists($dest) -or [IO.Directory]::Exists($dest)) { throw '사본 위치에 이미 항목이 있습니다. 덮어쓰지 않습니다.' }
    $temp=Join-Path $parent ('.fc-part-'+[guid]::NewGuid().ToString('N'))
    $source=$null;$output=$null;$sha=[Security.Cryptography.SHA256]::Create()
    try {
        $source=[IO.File]::Open($item.Path,'Open','Read','Read')
        $current=[IO.FileInfo]::new($item.Path)
        if($current.Length -ne $item.Bytes -or $current.LastWriteTimeUtc.Ticks -ne $item.Ticks) { throw '대상 확인 후 원본이 변경되었습니다. 편집을 마친 뒤 다시 백업하세요.' }
        $output=[IO.FileStream]::new($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None,1MB)
        $buffer=New-Object byte[] 1MB;$copied=0L
        while(($n=$source.Read($buffer,0,$buffer.Length)) -gt 0) {
            Backup-Pulse ('파일 복사 중: '+[IO.Path]::GetFileName($item.Path))
            $output.Write($buffer,0,$n);[void]$sha.TransformBlock($buffer,0,$n,$buffer,0);$copied+=$n
        }
        $output.Flush($true);$output.Dispose();$output=$null
        [void]$sha.TransformFinalBlock([byte[]]@(),0,0);$digest=[BitConverter]::ToString($sha.Hash).Replace('-','')
        if($copied -ne $item.Bytes -or (Get-BackupFileHash $temp) -ne $digest) { throw '복사한 파일의 내용 확인에 실패했습니다.' }
        $current.Refresh()
        if($current.Length -ne $item.Bytes -or $current.LastWriteTimeUtc.Ticks -ne $item.Ticks) { throw '복사 중 원본이 변경되었습니다.' }
        [IO.File]::SetLastWriteTimeUtc($temp,[datetime]::new($item.Ticks,[DateTimeKind]::Utc))
        Assert-BackupNoLinks $parent
        [IO.File]::Move($temp,$dest)
        return [pscustomobject]@{Destination=$dest;Hash=$digest}
    } finally {
        if($output){$output.Dispose()};if($source){$source.Dispose()};$sha.Dispose()
        if([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}
function Write-BackupCsvRow($writer,$values) {
    $line=@($values | ForEach-Object { '"'+([string]$_).Replace('"','""')+'"' }) -join ','
    $writer.WriteLine($line);$writer.Flush()
}
function Invoke-VerifiedBackup($sources,[string]$destination,[string]$chatState='확인 필요') {
    $script:LastBackupFolder=$null
    $base=Assert-BackupBase $destination
    $plan=New-BackupPlan $sources $base
    if($plan.Files.Count -eq 0 -and $plan.Dirs.Count -eq 0) { throw ('백업 가능한 대상이 없습니다. 폴더 선택과 제외 사유를 확인하세요. '+(@($plan.Issues | Select-Object -First 1).Reason)) }
    $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($base))
    if($drive.AvailableFreeSpace -lt ($plan.Bytes+64MB)) { throw ('저장 공간이 부족합니다. 파일 합계 {0:N1} GB와 추가 여유 공간이 필요합니다.' -f ($plan.Bytes/1GB)) }
    [void][IO.Directory]::CreateDirectory($base);Assert-BackupNoLinks $base
    $safeName=($env:COMPUTERNAME+'_'+$env:USERNAME) -replace '[\\/:*?"<>|]','_'
    $job=Join-Path $base ($safeName+'_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'_'+[guid]::NewGuid().ToString('N').Substring(0,6))
    [void][IO.Directory]::CreateDirectory($job)
    $script:LastBackupFolder=$job
    Save-RestoreDefaultFolder $job
    $info=Join-Path $job '_백업정보';[void][IO.Directory]::CreateDirectory($info)
    $csv=Join-Path $info '원래위치목록.csv'
    $stream=[IO.FileStream]::new($csv,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    $writer=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($true))
    $result=[ordered]@{Version='2.4';Started=(Get-Date).ToString('o');Finished='';Folder=$job;Sources=@($sources);ChatData=$chatState;TargetFiles=$plan.Files.Count;Copied=0;Failed=0;Unprocessed=$plan.Files.Count;Review=$plan.Issues.Count;Bytes=0L;Stopped=$false;Reason='';Complete=$false;Manifest=$csv}
    if($chatState -eq '확인 필요') { $result.Review++ }
    try {
        $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $info '백업결과.json') -Encoding UTF8 -ErrorAction Stop
        '백업 진행 중. 최종 결과는 백업결과.json에 기록됩니다.' | Set-Content -LiteralPath (Join-Path $info '복원안내.txt') -Encoding UTF8 -ErrorAction Stop
        Write-BackupCsvRow $writer @('구분','결과','원래 위치','백업 상대경로','크기(바이트)','수정일(UTC)','내용 확인값','바로가기 원본','사유')
        foreach($issue in $plan.Issues) { Write-BackupCsvRow $writer @('확인 필요','제외/실패',$issue.Path,'','','','','',$issue.Reason) }
        if($chatState -eq '확인 필요') { Write-BackupCsvRow $writer @('사내 메신저','확인 필요','','','','','','','사내 메신저·추가 업무 폴더 포함 여부를 확인하지 않았습니다.') }
        foreach($link in $plan.Links) { Write-BackupCsvRow $writer @('바로가기 연결','대상 확인',$link.Path,(Get-BackupRelativePath $link.Target),'','','',$link.Target,'원본 자료를 함께 복사 대상으로 등록했습니다. 파일별 복사 결과도 확인하세요.') }
        foreach($dir in $plan.Dirs) {
            Backup-Pulse '원래 폴더 구조를 만드는 중'
            try {
                $dest=Get-BackupDestination $job $dir;[void][IO.Directory]::CreateDirectory($dest)
                Write-BackupCsvRow $writer @('폴더','구조 생성',$dir,(Get-BackupRelativePath $dir),'','','','','')
            } catch { $result.Review++;Write-BackupCsvRow $writer @('폴더','실패',$dir,'','','','','',$_.Exception.Message) }
        }
        foreach($item in $plan.Files) {
            Backup-Pulse ('백업 및 내용 확인: {0:N0} / {1:N0}개' -f $result.Copied,$result.TargetFiles)
            try {
                $copied=Copy-VerifiedBackupFile $item $job
                Write-BackupCsvRow $writer @('파일','내용 확인됨',$item.Path,(Get-BackupRelativePath $item.Path),$item.Bytes,([datetime]::new($item.Ticks,[DateTimeKind]::Utc).ToString('o')),$copied.Hash,'','')
                $result.Copied++;$result.Bytes+=$item.Bytes;$result.Unprocessed--
            } catch {
                if($script:BackupCancel -or $script:Cancel -or $_.Exception -is [OperationCanceledException]) { throw }
                $result.Failed++;$result.Unprocessed--
                Write-BackupCsvRow $writer @('파일','실패',$item.Path,(Get-BackupRelativePath $item.Path),$item.Bytes,'','','',$_.Exception.Message)
                if($drive.AvailableFreeSpace -lt 8MB) { throw '백업 저장 드라이브의 여유 공간이 부족하여 멈췄습니다.' }
            }
        }
    } catch { $result.Stopped=$true;$result.Reason=$_.Exception.Message }
    finally {
        try { $writer.Flush();$stream.Flush($true) } finally { $writer.Dispose() }
    }
    $result.Finished=(Get-Date).ToString('o')
    $result.Complete=(-not $result.Stopped -and $result.Failed -eq 0 -and $result.Review -eq 0 -and $result.Unprocessed -eq 0)
    $json=Join-Path $info '백업결과.json';$result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $json -Encoding UTF8 -ErrorAction Stop
    $guide=@"
업무망 파일정리 도우미 2.4
백업 위치: $job
대상 $($result.TargetFiles)개 / 내용 확인 $($result.Copied)개 / 실패 $($result.Failed)개 / 미처리 $($result.Unprocessed)개 / 확인 필요 $($result.Review)건
사내 메신저·추가 폴더 확인: $chatState
중단 사유: $($result.Reason)

C·D 폴더는 원래 드라이브입니다. 하위 폴더 구조를 보존합니다.
원래위치목록.csv: 원본 경로, 사본 상대경로, 파일별 처리 결과.
복원: 필요한 사본을 새 PC의 해당 폴더로 복사합니다.
사내 메신저·특수 프로그램 자료 복원은 기관 전산 안내에 따릅니다.
원본은 변경하지 않았습니다. 시스템·프로그램·계정 설정의 전체 백업은 아닙니다.
"@
    $guide | Set-Content -LiteralPath (Join-Path $info '복원안내.txt') -Encoding UTF8 -ErrorAction Stop
    return [pscustomobject]$result
}

function Get-DefaultBackupSources {
    $backupProfile=[Environment]::GetFolderPath('UserProfile');if(-not $backupProfile){$backupProfile=$env:USERPROFILE}
    $downloads='';if($backupProfile){$downloads=Join-Path $backupProfile 'Downloads'}
    $key=$null
    try { $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders');if($key) { $configured=[string]$key.GetValue('{374DE290-123F-4565-9164-39C4925E467B}');if($configured){$downloads=[Environment]::ExpandEnvironmentVariables($configured)} } } catch {} finally { if($key){$key.Dispose()} }
    $items=@(
        @('바탕 화면',[Environment]::GetFolderPath('DesktopDirectory')),
        @('문서',[Environment]::GetFolderPath('MyDocuments')),
        @('다운로드',$downloads),
        @('사진',[Environment]::GetFolderPath('MyPictures')),
        @('동영상',[Environment]::GetFolderPath('MyVideos')),
        @('음악',[Environment]::GetFolderPath('MyMusic')),
        @('즐겨찾기',[Environment]::GetFolderPath('Favorites')),
        @('사내 메신저 자료',(Join-Path ([IO.Path]::GetPathRoot($env:SystemRoot)) 'iTalk Messenger\data'))
    )
    foreach($item in $items) {
        if(-not $item[1]) { continue }
        try {
            $local=Get-BackupLocalPath $item[1]
            if([IO.Directory]::Exists($local)) { [pscustomobject]@{Name=$item[0];Path=$local;Note='하위 폴더와 파일을 함께 복사합니다.'} }
            elseif($item[0] -ne '사내 메신저 자료') { [pscustomobject]@{Name=$item[0];Path=$local;Note='기본 폴더를 읽지 못했습니다. 없거나 권한이 없으면 백업 결과에 확인 필요로 남깁니다.'} }
        } catch { [pscustomobject]@{Name=$item[0];Path=$item[1];Note='로컬에서 접근할 수 없는 기본 경로입니다. 결과에서 확인이 필요합니다.'} }
    }
    foreach($browser in @(@('Edge','Microsoft\Edge\User Data'),@('Chrome','Google\Chrome\User Data'))) {
        $backupLocal=[Environment]::GetFolderPath('LocalApplicationData');if(-not $backupLocal){$backupLocal=$env:LOCALAPPDATA};if(-not $backupLocal){continue}
        $root=Join-Path $backupLocal $browser[1]
        try{$root=Get-BackupLocalPath $root}catch{continue}
        if(-not [IO.Directory]::Exists($root)) { continue }
        try {
            foreach($dir in [IO.Directory]::GetDirectories($root)) {
                if([IO.Path]::GetFileName($dir) -ne 'Default' -and [IO.Path]::GetFileName($dir) -notlike 'Profile *') { continue }
                $path=Join-Path $dir 'Bookmarks'
                if([IO.File]::Exists($path)) { [pscustomobject]@{Name=($browser[0]+' 즐겨찾기 · '+[IO.Path]::GetFileName($dir));Path=$path;Note='즐겨찾기 원본 파일만 복사합니다. 브라우저 전체 설정·암호는 포함하지 않습니다.'} }
            }
        } catch {}
    }
}
function Get-BackupResultText($result) {
    $state='백업 완료 (선택 대상)'
    if(-not $result.Complete) { $state='백업 확인 필요' }
    if($result.Stopped) { $state='백업 중단 · 일부만 복사함' }
    return ('{0} | 복사·내용 확인 {1:N0} / {2:N0}개 · 실패 {3:N0}개 · 미처리 {4:N0}개 · 확인 필요 {5:N0}건' -f $state,$result.Copied,$result.TargetFiles,$result.Failed,$result.Unprocessed,$result.Review)
}
function Add-BackupSourceRow($data,[string]$name,[string]$path,[string]$note='직접 추가한 자료 폴더입니다.') {
    foreach($row in $data.Rows) { if(([string]$row['원래 위치']).Equals($path,[StringComparison]::OrdinalIgnoreCase)) { $row['백업']=$true;return } }
    [void]$data.Rows.Add($true,$name,$path,$note)
}
function New-BackupDialog {
    $dialog=[Windows.Forms.Form]::new();$dialog.Text='PC 백업';$dialog.Size='1100,760';$dialog.MinimumSize='980,700';$dialog.StartPosition='CenterParent';$dialog.Font=[Drawing.Font]::new('Malgun Gothic',9)
    $note=[Windows.Forms.Label]::new();$note.Dock='Top';$note.Height=100;$note.Padding='14,10,12,3'
    $note.Text="선택한 자료를 새 백업 폴더에 복사하고 사본의 내용을 확인합니다. 원본은 그대로 둡니다.`n바탕 화면·문서·다운로드 등 기본 사용자 폴더를 미리 선택합니다. 다른 업무 폴더가 목록에 없으면 [폴더 추가]로 넣으세요.`n사내 메신저 자동 저장 폴더가 따로 있다면 [메신저 폴더 추가]로 지정하세요. 백업 전 문서·메신저·브라우저는 종료해 주세요.`n바로가기만 있는 자료는 실제 원본도 함께 찾습니다. 찾지 못한 원본·잠긴 파일은 결과에 표시합니다."
    $destinationPanel=[Windows.Forms.Panel]::new();$destinationPanel.Dock='Top';$destinationPanel.Height=76;$destinationPanel.Width=$dialog.ClientSize.Width
    $destLabel=[Windows.Forms.Label]::new();$destLabel.Text='백업 저장 폴더';$destLabel.Location='14,12';$destLabel.Size='115,24'
    $dest=[Windows.Forms.TextBox]::new();$dest.Location='132,9';$dest.Width=770;$dest.Anchor='Top,Left,Right'
    if([IO.Directory]::Exists('D:\')) { $dest.Text='D:\백업폴더' }
    $pickDest=[Windows.Forms.Button]::new();$pickDest.Text='위치 선택';$pickDest.Location='914,7';$pickDest.Size='145,29';$pickDest.Anchor='Top,Right'
    $destNote=[Windows.Forms.Label]::new();$destNote.Location='132,42';$destNote.Size='910,30';$destNote.Anchor='Top,Left,Right';$destNote.Text='안내문 기준: D:\백업폴더. 저장 폴더 아래에 PC·사용자·날짜별 새 폴더를 만듭니다.'
    if(-not $dest.Text) { $destNote.Text='D: 드라이브가 없는 PC는 기관 안내(웹하드·네트워크 백업 등)를 이용하거나 허용된 별도 로컬 드라이브를 지정하세요.' }
    $destinationPanel.Controls.AddRange(@($destLabel,$dest,$pickDest,$destNote))
    $tools=[Windows.Forms.FlowLayoutPanel]::new();$tools.Dock='Top';$tools.Height=40;$tools.Padding='12,3,0,0';$tools.WrapContents=$false
    $add=[Windows.Forms.Button]::new();$add.Text='폴더 추가';$add.Width=100
    $chat=[Windows.Forms.Button]::new();$chat.Text='메신저 폴더 추가';$chat.Width=130
    $remove=[Windows.Forms.Button]::new();$remove.Text='선택 줄 제거';$remove.Width=110
    $noChat=[Windows.Forms.CheckBox]::new();$noChat.Text='사내 메신저 폴더 해당 없음';$noChat.AutoSize=$true;$noChat.Padding='10,3,0,0'
    $tools.Controls.AddRange(@($add,$chat,$remove,$noChat))
    $data=[Data.DataTable]::new();[void]$data.Columns.Add('백업',[bool]);[void]$data.Columns.Add('자료');[void]$data.Columns.Add('원래 위치');[void]$data.Columns.Add('설명')
    foreach($source in @(Get-DefaultBackupSources)) { Add-BackupSourceRow $data $source.Name $source.Path $source.Note }
    $view=[Windows.Forms.DataGridView]::new();$view.Dock='Fill';$view.AllowUserToAddRows=$false;$view.AllowUserToDeleteRows=$false;$view.RowHeadersVisible=$false;$view.AutoSizeColumnsMode='None';$view.ScrollBars='Both';$view.SelectionMode='FullRowSelect';$view.AutoGenerateColumns=$false
    foreach($name in @('백업','자료','원래 위치','설명')) {
        $column=$null;if($name -eq '백업'){$column=[Windows.Forms.DataGridViewCheckBoxColumn]::new()}else{$column=[Windows.Forms.DataGridViewTextBoxColumn]::new()}
        $column.Name=$name;$column.HeaderText=$name;$column.DataPropertyName=$name;[void]$view.Columns.Add($column)
    }
    $view.DataSource=$data
    $view.Columns['백업'].Width=52;$view.Columns['자료'].Width=160;$view.Columns['원래 위치'].Width=480;$view.Columns['설명'].Width=520
    foreach($column in $view.Columns) { $column.ReadOnly=($column.Name -ne '백업');$column.Resizable='True' }
    $view.Add_CurrentCellDirtyStateChanged({param($sender,$e) if($sender.IsCurrentCellDirty){[void]$sender.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit)}})
    $progress=[Windows.Forms.TextBox]::new();$progress.Dock='Bottom';$progress.Height=110;$progress.Multiline=$true;$progress.ReadOnly=$true;$progress.ScrollBars='Vertical'
    $progress.Text="한 번 설정하고 [백업 시작]을 누르면 대상 확인 → 복사 → 내용 확인 → 위치 목록 저장까지 진행합니다.`r`n백업 안에 C\Users\사용자\Documents 같은 원래 폴더 구조와 _백업정보\원래위치목록.csv를 남깁니다.`r`n사내 메신저 폴더 확인 여부를 체크하지 않으면 결과에 '확인 필요'로 남깁니다. 프로그램이 복사한 뒤 중요한 사본을 직접 열어 확인하세요."
    $bar=[Windows.Forms.FlowLayoutPanel]::new();$bar.Dock='Bottom';$bar.Height=56;$bar.Padding='12,8,0,0'
    $run=[Windows.Forms.Button]::new();$run.Text='백업 시작';$run.Size='180,34';$run.Font=[Drawing.Font]::new('Malgun Gothic',10,[Drawing.FontStyle]::Bold)
    if(-not [Windows.Forms.SystemInformation]::HighContrast) { $run.UseVisualStyleBackColor=$false;$run.BackColor=[Drawing.Color]::FromArgb(38,87,132);$run.ForeColor=[Drawing.Color]::White }
    $stop=[Windows.Forms.Button]::new();$stop.Text='중지';$stop.Size='85,34';$stop.Enabled=$false
    $open=[Windows.Forms.Button]::new();$open.Text='백업 폴더 열기';$open.Size='145,34';$open.Enabled=$false
    $reset=[Windows.Forms.Button]::new();$reset.Text='새 백업';$reset.Size='100,34';$reset.Visible=$false
    $close=[Windows.Forms.Button]::new();$close.Text='닫기';$close.Size='85,34'
    $bar.Controls.AddRange(@($run,$stop,$open,$reset,$close))
    $dialog.Controls.AddRange(@($view,$tools,$destinationPanel,$note,$progress,$bar))
    $context=@{Dialog=$dialog;Data=$data;View=$view;Destination=$dest;Progress=$progress;Run=$run;Stop=$stop;Open=$open;Reset=$reset;Close=$close;Add=$add;Chat=$chat;Remove=$remove;PickDestination=$pickDest;NoChat=$noChat;ChatPaths=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase);Running=$false;HadError=$false;Result=$null;Folder=''}
    $dialog.Tag=$context
    $pickDest.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag;$pick=[Windows.Forms.FolderBrowserDialog]::new();$pick.Description='Windows 설치 드라이브와 다른 백업 저장 위치를 선택하세요.';if($pick.ShowDialog($ctx.Dialog) -eq 'OK'){$ctx.Destination.Text=$pick.SelectedPath};$pick.Dispose()})
    $add.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag;$pick=[Windows.Forms.FolderBrowserDialog]::new();if($pick.ShowDialog($ctx.Dialog) -eq 'OK'){Add-BackupSourceRow $ctx.Data ([IO.Path]::GetFileName($pick.SelectedPath)) $pick.SelectedPath};$pick.Dispose()})
    $chat.Add_Click({param($sender,$e)
        $ctx=$sender.FindForm().Tag;$pick=[Windows.Forms.FolderBrowserDialog]::new();$pick.Description='사내 메신저 설정의 대화·파일 자동 저장 폴더를 선택하세요.'
        if($pick.ShowDialog($ctx.Dialog) -eq 'OK'){Add-BackupSourceRow $ctx.Data '사내 메신저 폴더' $pick.SelectedPath '사내 메신저 자동 저장 설정과 같은 위치인지 확인해 주세요.';[void]$ctx.ChatPaths.Add($pick.SelectedPath);$ctx.NoChat.Checked=$false};$pick.Dispose()
    })
    $remove.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag;$rows=@($ctx.View.SelectedRows | ForEach-Object {$_.DataBoundItem.Row});foreach($row in $rows){$ctx.Data.Rows.Remove($row)}})
    $stop.Add_Click({$script:BackupCancel=$true})
    $close.Add_Click({param($sender,$e) $sender.FindForm().Close()})
    $open.Add_Click({param($sender,$e) $ctx=$sender.FindForm().Tag;if([IO.Directory]::Exists($ctx.Folder)){$folderToOpen=$ctx.Folder;Invoke-Safe {Open-InExplorer $folderToOpen}}})
    $reset.Add_Click({param($sender,$e) Reset-BackupDialog $sender.FindForm().Tag})
    $run.Add_Click({param($sender,$e) Invoke-BackupDialogRun $sender.FindForm().Tag})
    $dialog.Add_FormClosing({param($sender,$e) if($sender.Tag.Running){$script:BackupCancel=$true;$e.Cancel=$true;$sender.Tag.Progress.Text='백업을 중지하는 중입니다. 중지가 끝난 뒤 닫아 주세요.'}})
    Update-BackupDialogState $context
    return $context
}
function Set-BackupButtonAccent($button,[bool]$accent) {
    $button.UseVisualStyleBackColor=$true
    $button.BackColor=[Drawing.SystemColors]::Control;$button.ForeColor=[Drawing.SystemColors]::ControlText
    if($accent -and -not [Windows.Forms.SystemInformation]::HighContrast) {
        $button.UseVisualStyleBackColor=$false;$button.BackColor=[Drawing.Color]::FromArgb(38,87,132);$button.ForeColor=[Drawing.Color]::White
    }
}
function Update-BackupDialogState($ctx) {
    $complete=($ctx.Result -and $ctx.Result.Complete)
    foreach($control in @($ctx.Add,$ctx.Chat,$ctx.Remove,$ctx.PickDestination,$ctx.Destination,$ctx.NoChat,$ctx.View)){$control.Enabled=(-not $ctx.Running -and -not $complete)}
    $ctx.Run.Enabled=(-not $ctx.Running -and -not $complete)
    $ctx.Stop.Enabled=$ctx.Running;$ctx.Close.Enabled=(-not $ctx.Running)
    $ctx.Reset.Visible=[bool]$complete;$ctx.Reset.Enabled=(-not $ctx.Running)
    $ctx.Open.Enabled=(-not $ctx.Running -and [bool]$ctx.Folder -and [IO.Directory]::Exists($ctx.Folder))
    if($ctx.Running){$ctx.Run.Text='백업 진행 중'}
    elseif($complete){$ctx.Run.Text='백업 완료'}
    elseif($ctx.Result -and $ctx.Result.Stopped){$ctx.Run.Text='새로 백업'}
    elseif($ctx.Result){$ctx.Run.Text='확인 후 다시 백업'}
    elseif($ctx.HadError){$ctx.Run.Text='다시 시도'}
    else{$ctx.Run.Text='백업 시작'}
    Set-BackupButtonAccent $ctx.Run $ctx.Run.Enabled
    Set-BackupButtonAccent $ctx.Open ([bool]$complete -and $ctx.Open.Enabled)
    if($complete){$ctx.Dialog.AcceptButton=$ctx.Open}else{$ctx.Dialog.AcceptButton=$ctx.Run}
}
function Reset-BackupDialog($ctx) {
    if($ctx.Running){return}
    $ctx.Result=$null;$ctx.HadError=$false;$ctx.Folder=''
    $ctx.Progress.Text='새 백업: 대상과 저장 위치를 확인한 뒤 [백업 시작]을 누르세요. 기존 백업은 보존하며 새 작업 폴더에 복사합니다.'
    Update-BackupDialogState $ctx
}
function Invoke-BackupDialogRun($ctx) {
    if($ctx.Running -or ($ctx.Result -and $ctx.Result.Complete)) { return }
    [void]$ctx.View.EndEdit()
    $sources=@($ctx.Data.Rows | Where-Object { $_['백업'] } | ForEach-Object {[string]$_['원래 위치']})
    if($sources.Count -eq 0) { $ctx.Progress.Text='백업할 자료 폴더를 한 개 이상 선택해 주세요.';return }
    $chatState='확인 필요'
    if($ctx.NoChat.Checked){$chatState='사용 안 함'}
    foreach($path in $sources){if($ctx.ChatPaths.Contains($path)){$chatState='설정 경로 직접 지정'}}
    $ctx.Running=$true;$ctx.HadError=$false;$script:BackupCancel=$false;$script:BackupUi=$ctx;$ctx.Result=$null;$ctx.Folder=''
    Set-Busy $true
    Update-BackupDialogState $ctx
    try {
        $ctx.Result=Invoke-VerifiedBackup $sources $ctx.Destination.Text $chatState
        $ctx.Folder=$ctx.Result.Folder
        $ctx.Progress.Text=(Get-BackupResultText $ctx.Result)+"`r`n백업 위치: "+$ctx.Folder+"`r`n_백업정보\원래위치목록.csv와 복원안내.txt를 확인하세요. 중요한 사본은 실제로 열어 확인해 주세요."
        if($ctx.Result.Reason){$ctx.Progress.AppendText("`r`n중단 사유: "+$ctx.Result.Reason)}
    } catch {
        $ctx.HadError=$true
        $ctx.Progress.Text='백업을 완료하지 못했습니다. '+$_.Exception.Message
        if($script:LastBackupFolder){$ctx.Folder=$script:LastBackupFolder;$ctx.Progress.AppendText("`r`n일부 사본이 있을 수 있는 위치: "+$ctx.Folder)}
        Write-ErrLog '업그레이드 백업' $_.Exception.ToString()
    } finally {
        $ctx.Running=$false;$script:BackupUi=$null;$ctx.Stop.Enabled=$false
        Update-BackupDialogState $ctx
        if($ctx.Result -and $ctx.Result.Complete -and $ctx.Open.Enabled){[void]$ctx.Open.Select()}
        Set-Busy $false;Show-Count;Update-SimilarityPager
    }
}
function Show-UpgradeBackup {
    if (-not (Assert-LicensedAction 'PC 백업')) { return }
    $ctx=New-BackupDialog
    try { [void](Show-ModalDialog $ctx.Dialog) } finally { $ctx.Dialog.Dispose() }
}
# PC restore extension: manifest-driven, no overwrite, SHA-256 verification.
$script:RestoreCancel=$false
function Restore-Within([string]$child,[string]$root) {
    return $child.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $child.StartsWith($root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)
}
function Restore-NoLinks([string]$path) {
    $walk=$path
    while($walk) {
        if([IO.File]::Exists($walk) -or [IO.Directory]::Exists($walk)) {
            if(([IO.File]::GetAttributes($walk) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "연결 경로는 허용하지 않습니다: $walk" }
        }
        $walk=[IO.Path]::GetDirectoryName($walk)
    }
}
function Restore-Target([string]$old,[bool]$mapProfile) {
    if($old -notmatch '^[A-Za-z]:\\' -or $old -match '[\x00-\x1F]') { throw '원래 위치가 올바른 절대 경로가 아닙니다.' }
    $target=$old
    if($mapProfile -and $old -match '^[A-Za-z]:\\Users\\[^\\]+(?=\\|$)') {
        $oldProfile=$Matches[0]
        $profile=[Environment]::GetFolderPath('UserProfile')
        if(-not $profile -or $profile -notmatch '^[A-Za-z]:\\') { throw '현재 사용자 프로필을 확인할 수 없습니다.' }
        $target=$profile+$old.Substring($oldProfile.Length)
    }
    $full=[IO.Path]::GetFullPath($target)
    if(-not $full.Equals($target,[StringComparison]::OrdinalIgnoreCase) -or $full.Length -le 3) { throw '원래 위치에 비정상 경로 구간이 있습니다.' }
    if($full -match '^[A-Za-z]:\\(?:Windows|Program Files(?: \(x86\))?)(?:\\|$)') { throw 'Windows 시스템·프로그램 폴더로는 복원하지 않습니다.' }
    Restore-NoLinks $full
    return $full
}
function Find-RestoreJob([string]$selected) {
    if([string]::IsNullOrWhiteSpace($selected) -or -not [IO.Directory]::Exists($selected)) { return $null }
    $root=[IO.Path]::GetFullPath($selected)
    Restore-NoLinks $root
    # The picker may point at the job, its _백업정보 folder, or its parent backup root.
    if([IO.Path]::GetFileName($root.TrimEnd('\')) -eq '_백업정보') { $root=[IO.Path]::GetDirectoryName($root.TrimEnd('\')) }
    $direct=Join-Path (Join-Path $root '_백업정보') '원래위치목록.csv'
    if([IO.File]::Exists($direct)) { return $root }
    # Scan only immediate children. Never traverse unrelated personal folders recursively.
    $found=@()
    foreach($child in [IO.Directory]::EnumerateDirectories($root)) {
        try {
            Restore-NoLinks $child
            $manifest=Join-Path (Join-Path $child '_백업정보') '원래위치목록.csv'
            if([IO.File]::Exists($manifest)) {
                $found+= [pscustomobject]@{Job=$child;When=[IO.File]::GetLastWriteTimeUtc($manifest)}
            }
        } catch { continue }
    }
    if($found.Count -eq 0) { return $null }
    return ($found | Sort-Object When -Descending | Select-Object -First 1).Job
}
function Get-RestoreDefaultFolder {
    $candidates=[Collections.Generic.List[string]]::new()
    if($script:LastBackupFolder){$candidates.Add([string]$script:LastBackupFolder)}
    try {
        $saved=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'OfflineFileCleaner\last-backup.txt'
        if([IO.File]::Exists($saved)) {$candidates.Add(([IO.File]::ReadAllText($saved,[Text.Encoding]::UTF8)).Trim())}
    } catch {}
    $candidates.Add('D:\백업폴더')
    foreach($candidate in $candidates) {
        try { $job=Find-RestoreJob $candidate; if($job) {return $job} } catch {}
    }
    foreach($candidate in $candidates) { if($candidate -and [IO.Directory]::Exists($candidate)){return $candidate} }
    return 'D:\백업폴더'
}
function Save-RestoreDefaultFolder([string]$job) {
    try {
        $config=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'OfflineFileCleaner'
        [void][IO.Directory]::CreateDirectory($config)
        [IO.File]::WriteAllText((Join-Path $config 'last-backup.txt'),$job,[Text.UTF8Encoding]::new($false))
    } catch {} # Optional convenience, never break backup/restore.
}
function Read-RestorePlan([string]$job,[bool]$mapProfile) {
    $selected=$job
    $job=Find-RestoreJob $selected
    if(-not $job) { throw '백업 목록을 찾지 못했습니다. D:\백업폴더 또는 날짜별 백업 폴더를 선택하세요. _백업정보\원래위치목록.csv가 필요합니다.' }
    $job=[IO.Path]::GetFullPath($job)
    Restore-NoLinks $job
    $info=Join-Path $job '_백업정보'
    $csv=Join-Path $info '원래위치목록.csv'
    if(-not [IO.File]::Exists($csv)) { throw '백업 목록 CSV가 없습니다. 백업 작업 폴더를 선택하세요.' }
    $rows=@(Import-Csv -LiteralPath $csv -Encoding UTF8 -ErrorAction Stop)
    $plan=[Collections.Generic.List[object]]::new()
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($r in $rows) {
        if($r.'구분' -ne '파일' -or $r.'결과' -ne '내용 확인됨') { continue }
        $relative=[string]$r.'백업 상대경로';$old=[string]$r.'원래 위치';$hash=[string]$r.'내용 확인값'
        $expected=0L
        if(-not [long]::TryParse([string]$r.'크기(바이트)',[ref]$expected) -or $expected -lt 0) { throw "잘못된 파일 크기: $old" }
        if($hash -notmatch '^[a-fA-F0-9]{64}$' -or $relative -notmatch '^[A-Za-z]\\' -or $relative -match '(^|\\)\.\.?($|\\)' -or $relative -match '[\x00-\x1F]') { throw "백업 목록의 경로/해시가 올바르지 않습니다: $old" }
        $required=$old.Substring(0,1).ToUpperInvariant()+'\'+$old.Substring(3)
        if($old -notmatch '^[A-Za-z]:\\' -or -not $relative.Equals($required,[StringComparison]::OrdinalIgnoreCase)) { throw "원래 위치와 백업 경로가 일치하지 않습니다: $old" }
        $source=[IO.Path]::GetFullPath((Join-Path $job $relative))
        if(-not (Restore-Within $source $job) -or (Restore-Within $source $info)) { throw '백업 폴더 외부 또는 관리 파일 경로입니다.' }
        Restore-NoLinks $source
        $target=Restore-Target $old $mapProfile
        if((Restore-Within $target $job) -or (Restore-Within $job $target)) { throw '복원 위치와 백업 폴더가 겹칩니다.' }
        if(-not $seen.Add($target)) { throw "중복 복원 대상: $target" }
        $state='복원 가능'
        if(-not [IO.File]::Exists($source)) {$state='백업 파일 없음'}
        elseif(([IO.FileInfo]::new($source)).Length -ne $expected) {$state='백업 크기 오류'}
        elseif([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) {$state='기존 파일 있음 (건너뜀)'}
        $plan.Add([pscustomobject]@{Select=($state -eq '복원 가능');Status=$state;Source=$source;Destination=$target;Hash=$hash.ToUpperInvariant();Bytes=$expected;Original=$old})
    }
    if($plan.Count -eq 0) { throw '백업 목록에 내용 확인된 파일이 없습니다.' }
    return $plan
}
function Invoke-RestoreCopy($item,[string]$job,[string]$logDir) {
    $source=$item.Source;$target=$item.Destination
    Restore-NoLinks $source;Restore-NoLinks $target
    if(-not (Restore-Within $source $job)) { throw '백업 외부 경로는 읽지 않습니다.' }
    if([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) { return '기존 파일 있음 (건너뜀)' }
    if(-not [IO.File]::Exists($source) -or ([IO.FileInfo]::new($source)).Length -ne $item.Bytes) { throw '백업 파일이 없거나 크기가 달라졌습니다.' }
    if((Get-FileHash -LiteralPath $source -Algorithm SHA256 -ErrorAction Stop).Hash -ne $item.Hash) { throw '백업 사본의 SHA-256 검증에 실패했습니다.' }
    $parent=[IO.Path]::GetDirectoryName($target)
    Restore-NoLinks $parent
    [void][IO.Directory]::CreateDirectory($parent)
    Restore-NoLinks $parent
    $temp=Join-Path $parent ('.restore-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        $input=[IO.File]::Open($source,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try {
            $output=[IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try {
                $buffer=New-Object byte[] 1048576
                while(($n=$input.Read($buffer,0,$buffer.Length)) -gt 0) {
                    if($script:RestoreCancel) { throw [OperationCanceledException]::new('사용자가 복원을 중지했습니다.') }
                    $output.Write($buffer,0,$n)
                }
                $output.Flush($true)
            } finally {$output.Dispose()}
        } finally {$input.Dispose()}
        if((Get-FileHash -LiteralPath $temp -Algorithm SHA256 -ErrorAction Stop).Hash -ne $item.Hash) { throw '복사한 파일 검증에 실패했습니다.' }
        # Move is atomic on this volume; never replace existing destination.
        [IO.File]::Move($temp,$target)
        if((Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash -ne $item.Hash) { throw '복원된 파일의 최종 검증에 실패했습니다. 파일을 확인하세요.' }
        return '복원 성공'
    } finally { if([IO.File]::Exists($temp)) {[IO.File]::Delete($temp)} }
}
function Show-PcRestore {
    if (-not (Assert-LicensedAction 'PC 복원')) { return }
    $dialog=[Windows.Forms.Form]::new();$dialog.Text='3. PC 복원 - 기존 파일 덮어쓰기 없음';$dialog.Size=[Drawing.Size]::new(1150,740);$dialog.MinimumSize=[Drawing.Size]::new(930,600);$dialog.StartPosition='CenterParent';$dialog.Font=[Drawing.Font]::new('Malgun Gothic',9)
    # High-visibility full-width picker on its own row. Works at increased DPI.
    $head=[Windows.Forms.TableLayoutPanel]::new();$head.Dock='Top';$head.Height=202
    $head.ColumnCount=1;$head.RowCount=4;$head.AutoSize=$false
    [void]$head.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent,100))
    foreach($h in @(64,43,40,55)) {[void]$head.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute,$h))}
    $browse=[Windows.Forms.Button]::new()
    $browse.Text='  백업 폴더 선택 / 변경  (클릭)  '
    $browse.Dock='Fill';$browse.Margin=[Windows.Forms.Padding]::new(16,11,16,6)
    $browse.Font=[Drawing.Font]::new('Malgun Gothic',12,[Drawing.FontStyle]::Bold)
    $browse.BackColor=[Drawing.Color]::FromArgb(19,98,184);$browse.ForeColor=[Drawing.Color]::White
    $browse.FlatStyle=[Windows.Forms.FlatStyle]::Flat;$browse.FlatAppearance.BorderSize=0
    $browse.UseVisualStyleBackColor=$false
    $folder=[Windows.Forms.TextBox]::new();$folder.Dock='Fill';$folder.ReadOnly=$true
    $folder.Font=[Drawing.Font]::new('Malgun Gothic',10)
    $folder.Margin=[Windows.Forms.Padding]::new(16,6,16,5)
    $map=[Windows.Forms.CheckBox]::new();$map.Text='이전 PC의 C:\Users\사용자명 을 현재 PC 사용자 폴더로 변환';$map.Checked=$true;$map.Dock='Fill'
    $map.Margin=[Windows.Forms.Padding]::new(18,7,4,3)
    $hint=[Windows.Forms.Label]::new();$hint.Text='백업 위치가 자동 지정됩니다. 위 파란 버튼으로 변경 가능. D:\백업폴더 같은 상위 폴더도 선택할 수 있으며 최신 백업을 찾아줍니다. 기존 파일은 덮어쓰지 않습니다.'
    $hint.Dock='Fill';$hint.AutoEllipsis=$true;$hint.Margin=[Windows.Forms.Padding]::new(18,5,12,3)
    $head.Controls.Add($browse,0,0);$head.Controls.Add($folder,0,1)
    $head.Controls.Add($map,0,2);$head.Controls.Add($hint,0,3)
    $grid=[Windows.Forms.DataGridView]::new();$grid.Dock='Fill';$grid.AutoGenerateColumns=$false;$grid.AllowUserToAddRows=$false;$grid.AllowUserToDeleteRows=$false;$grid.RowHeadersVisible=$false;$grid.SelectionMode='FullRowSelect';$grid.AutoSizeColumnsMode='None'
    foreach($col in @(@('선택','Select',55),@('상태','Status',170),@('원래 위치','Original',360),@('복원 위치','Destination',460))) {
        if($col[1] -eq 'Select') {$c=[Windows.Forms.DataGridViewCheckBoxColumn]::new()} else {$c=[Windows.Forms.DataGridViewTextBoxColumn]::new()}
        $c.HeaderText=$col[0];$c.DataPropertyName=$col[1];$c.Name=$col[1];$c.Width=$col[2];$c.ReadOnly=($col[1] -ne 'Select');[void]$grid.Columns.Add($c)
    }
    $grid.Add_CurrentCellDirtyStateChanged({param($sender,$e) if($sender.IsCurrentCellDirty){[void]$sender.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit)}})
    $status=[Windows.Forms.TextBox]::new();$status.Multiline=$true;$status.ReadOnly=$true;$status.ScrollBars='Vertical';$status.Dock='Bottom';$status.Height=100;$status.Text='백업 작업 폴더(내부에 _백업정보 폴더가 있는 위치)를 선택하세요.'
    $buttons=[Windows.Forms.FlowLayoutPanel]::new();$buttons.Dock='Bottom';$buttons.Height=56;$buttons.Padding=[Windows.Forms.Padding]::new(12,8,0,0)
    $run=[Windows.Forms.Button]::new();$run.Text='선택 파일 복원';$run.Size=[Drawing.Size]::new(170,34);$run.Enabled=$false
    $stop=[Windows.Forms.Button]::new();$stop.Text='중지';$stop.Size=[Drawing.Size]::new(80,34);$stop.Enabled=$false
    $close=[Windows.Forms.Button]::new();$close.Text='닫기';$close.Size=[Drawing.Size]::new(80,34)
    $buttons.Controls.AddRange(@($run,$stop,$close));$dialog.Controls.AddRange(@($grid,$head,$status,$buttons))
    $ctx=@{Job='';Busy=$false;Items=$null}
    $load={
        if(-not $ctx.Job){return}
        try {
            $resolved=Find-RestoreJob $ctx.Job
            if(-not $resolved){throw '백업 목록 CSV가 없습니다. D:\백업폴더 또는 날짜별 작업 폴더를 선택하세요.'}
            $ctx.Job=$resolved;$folder.Text=$resolved
            Save-RestoreDefaultFolder $resolved
            $ctx.Items=[Collections.Generic.List[object]]::new()
            foreach($entry in @(Read-RestorePlan $ctx.Job $map.Checked)) {$ctx.Items.Add($entry)}
            $binding=[Data.DataTable]::new()
            [void]$binding.Columns.Add('Select',[bool])
            foreach($name in @('Status','Original','Destination')){[void]$binding.Columns.Add($name,[string])}
            foreach($entry in $ctx.Items){[void]$binding.Rows.Add($entry.Select,$entry.Status,$entry.Original,$entry.Destination)}
            $grid.DataSource=$binding
            $run.Enabled=($ctx.Items.Count -gt 0)
            $ready=@($ctx.Items | Where-Object {$_.Status -eq '복원 가능'}).Count
            $status.Text=('목록 {0:N0}개 · 복원 가능 {1:N0}개. 기존 파일 충돌은 제외됩니다. 백업 해시는 복원 시 다시 검증합니다.' -f $ctx.Items.Count,$ready)
        } catch {$run.Enabled=$false;$grid.DataSource=$null;$status.Text='목록 오류: '+$_.Exception.Message}
    }
    $browse.Add_Click({
        $pick=[Windows.Forms.FolderBrowserDialog]::new();$pick.Description='백업 저장 위치를 선택하세요. D:\백업폴더 또는 날짜별 백업 작업 폴더 모두 가능합니다.';if([IO.Directory]::Exists($folder.Text)){$pick.SelectedPath=$folder.Text}elseif([IO.Directory]::Exists('D:\백업폴더')){$pick.SelectedPath='D:\백업폴더'}
        try {if($pick.ShowDialog($dialog) -eq 'OK'){$ctx.Job=$pick.SelectedPath;$folder.Text=$ctx.Job;& $load}} finally {$pick.Dispose()}
    })
    $map.Add_CheckedChanged({if(-not $ctx.Busy){& $load}})
    $stop.Add_Click({$script:RestoreCancel=$true;$status.Text='현재 파일을 처리한 후 중지합니다.'})
    $close.Add_Click({$dialog.Close()})
    $dialog.Add_FormClosing({param($sender,$e) if($ctx.Busy){$script:RestoreCancel=$true;$e.Cancel=$true}})
    $run.Add_Click({
        $grid.EndEdit()
        $chosen=@()
        foreach($row in $grid.DataSource.Rows) {
            if($row['Select'] -and $row['Status'] -eq '복원 가능') {
                $target=[string]$row['Destination']
                $chosen+=@($ctx.Items | Where-Object {$_.Destination -eq $target})
            }
        }
        if($chosen.Count -eq 0){$status.Text='복원 가능한 파일을 선택해 주세요.';return}
        $confirm=[Windows.Forms.MessageBox]::Show(('선택한 {0:N0}개 파일을 지정된 경로로 복원합니다.`n기존 파일은 덮어쓰지 않습니다.`n계속하시겠습니까?' -f $chosen.Count).Replace('`n',[Environment]::NewLine),'PC 복원 확인',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Warning)
        if($confirm -ne [Windows.Forms.DialogResult]::Yes){return}
        $ctx.Busy=$true;$script:RestoreCancel=$false;$run.Enabled=$false;$browse.Enabled=$false;$map.Enabled=$false;$close.Enabled=$false;$stop.Enabled=$true
        $ok=0;$skipped=0;$failed=0
        $logFolder=Join-Path $ctx.Job '_백업정보'
        $logFile=Join-Path $logFolder ('복원기록_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'_'+[guid]::NewGuid().ToString('N').Substring(0,6)+'.csv')
        $logStream=$null;$writer=$null
        try {
            $logStream=[IO.File]::Open($logFile,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
            $writer=[IO.StreamWriter]::new($logStream,[Text.UTF8Encoding]::new($true))
            Write-BackupCsvRow $writer @('시간','결과','원래 위치','복원 위치','사유')
            $i=0
            foreach($item in $chosen) {
                if($script:RestoreCancel){break}
                $i++
                $status.Text=('복원 중 {0:N0}/{1:N0} · 성공 {2:N0} · 건너뜀 {3:N0} · 실패 {4:N0}' -f $i,$chosen.Count,$ok,$skipped,$failed)
                [Windows.Forms.Application]::DoEvents()
                try {
                    $state=Invoke-RestoreCopy $item $ctx.Job $logFolder
                    if($state -eq '복원 성공'){$ok++}else{$skipped++}
                    $item.Status=$state
                    foreach($r in $grid.DataSource.Rows){if($r['Destination'] -eq $item.Destination){$r['Status']=$state;$r['Select']=$false;break}}
                    Write-BackupCsvRow $writer @((Get-Date).ToString('o'),$state,$item.Original,$item.Destination,'')
                } catch {
                    $failed++;$item.Status='복원 실패'
                    foreach($r in $grid.DataSource.Rows){if($r['Destination'] -eq $item.Destination){$r['Status']='복원 실패';$r['Select']=$false;break}}
                    Write-BackupCsvRow $writer @((Get-Date).ToString('o'),'실패',$item.Original,$item.Destination,$_.Exception.Message)
                }
            }
        } catch {$status.Text='복원 기록 저장 실패. 작업을 중지합니다: '+$_.Exception.Message}
        finally {
            if($writer){$writer.Dispose()}elseif($logStream){$logStream.Dispose()}
            $ctx.Busy=$false;$stop.Enabled=$false;$browse.Enabled=$true;$map.Enabled=$true;$close.Enabled=$true
            $grid.Refresh();$run.Enabled=$true
            $status.Text=('완료 · 복원 {0:N0}개 / 기존 파일 건너뜀 {1:N0}개 / 실패 {2:N0}개 / 중지 {3}. 기록: {4}' -f $ok,$skipped,$failed,$script:RestoreCancel,$logFile)
        }
    })
    $ctx.Job=Get-RestoreDefaultFolder
    $folder.Text=$ctx.Job
    if([IO.Directory]::Exists($ctx.Job)) { & $load } else { $status.Text='기본 백업 폴더가 아직 없습니다. 파란 [백업 폴더 선택 / 변경] 버튼을 누르세요.' }
    try {[void](Show-ModalDialog $dialog)} finally {$dialog.Dispose()}
}

function Layout-MainBackupActions {
    $hero=$script:RecommendButton.Parent
    $width=[Math]::Max(175,[int](($hero.ClientSize.Width-420)/3)-10)
    $width=[Math]::Min(270,$width)
    $script:RecommendButton.Size=[Drawing.Size]::new($width,44)
    $script:BackupButton.Size=[Drawing.Size]::new($width,44)
    $script:RestoreButton.Size=[Drawing.Size]::new($width,44)
    $left=[Math]::Max(10,$hero.ClientSize.Width-($width*3+24))
    $script:RecommendButton.Location=[Drawing.Point]::new($left,18)
    $script:BackupButton.Location=[Drawing.Point]::new(($left+$width+12),18)
    $script:RestoreButton.Location=[Drawing.Point]::new(($left+($width+12)*2),18)
    $script:SummaryTitle.Width=[Math]::Max(140,$left-20)
    $script:SummarySub.Width=$script:SummaryTitle.Width
}
# =====================================================================
# v2.4 경량 바탕화면 정리 위젯 (모찌 캐릭터 + FileSystemWatcher + 잔소리 말풍선)
# =====================================================================
$script:MochiPngBase64 = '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'
$script:DesktopWidget = $null
$script:DesktopWatcher = $null
$script:DesktopNagBudget = 3
$script:DesktopNagCount = 0
$script:DesktopNagDate = (Get-Date -Format 'yyyy-MM-dd')

function Get-DesktopCleanSummary {
    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { return [pscustomobject]@{ Path=''; FileCount=0; ExtraVersions=0 } }
    $files = @([IO.Directory]::GetFiles($desk) | ForEach-Object { [IO.FileInfo]::new($_) } | Where-Object {
        $n = $_.Name
        $ext = $_.Extension.ToLowerInvariant()
        -not ($_.Attributes -band [IO.FileAttributes]::Hidden) -and
        $ext -notin @('.lnk','.url','.ini','.tmp','.crdownload','.part') -and
        -not $n.StartsWith('~$') -and -not $n.StartsWith('.')
    })
    $vGroups = @{}
    foreach ($f in $files) {
        $vb = Get-VersionBase ([IO.Path]::GetFileNameWithoutExtension($f.Name))
        if (-not $vb) { continue }
        $k = ($vb + '|' + $f.Extension).ToLowerInvariant()
        if (-not $vGroups.ContainsKey($k)) { $vGroups[$k] = 0 }
        $vGroups[$k]++
    }
    $extra = 0
    foreach ($c in $vGroups.Values) { if ($c -gt 1) { $extra += ($c - 1) } }
    return [pscustomobject]@{ Path=$desk; FileCount=$files.Count; ExtraVersions=$extra }
}

function Start-DesktopQuickScan {
    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { Show-Msg '바탕화면 폴더를 찾을 수 없습니다.'; return }
    if ($form) {
        if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
        $form.Activate(); $form.BringToFront()
    }
    $txtRoot.Text = $desk
    $script:Cache = $null
    Run-Batch
}

function Stop-DesktopWidget {
    if ($script:DesktopWatcher) {
        try { $script:DesktopWatcher.EnableRaisingEvents = $false; $script:DesktopWatcher.Dispose() } catch {}
        $script:DesktopWatcher = $null
    }
    if ($script:DesktopWidget) {
        try {
            $w = $script:DesktopWidget
            $script:DesktopWidget = $null
            if ($w.Tag -and $w.Tag.Image) { $w.Tag.Image.Dispose() }
            if ($w.Tag -and $w.Tag.Timer) { $w.Tag.Timer.Stop(); $w.Tag.Timer.Dispose() }
            if (-not $w.IsDisposed) { $w.Close(); $w.Dispose() }
        } catch {}
    }
}

function Show-WidgetBubble([string]$Message, [bool]$Hop = $true) {
    $w = $script:DesktopWidget
    if (-not $w -or $w.IsDisposed) { return }
    $action = [Action]{
        if (-not $script:DesktopWidget -or $script:DesktopWidget.IsDisposed) { return }
        $tag = $script:DesktopWidget.Tag
        $tag.Bubble.Text = $Message
        $tag.Bubble.Visible = $true
        $tag.HideAt = (Get-Date).AddSeconds(9)
        if ($Hop) { $tag.HopStep = 6 }
    }
    if ($w.InvokeRequired) { [void]$w.BeginInvoke($action) } else { $action.Invoke() }
}

function Show-DesktopWidget {
    if ($script:DesktopWidget -and -not $script:DesktopWidget.IsDisposed) {
        $script:DesktopWidget.Activate()
        $sum = Get-DesktopCleanSummary
        Show-WidgetBubble ("바탕화면에 파일 $($sum.FileCount)개 (중복·버전 후보 $($sum.ExtraVersions)개)`n클릭하면 바로 정리해 드려요!") $true
        return
    }

    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { Show-Msg '바탕화면 폴더를 찾을 수 없습니다.'; return }

    $w = [Windows.Forms.Form]::new()
    $w.Text = '모찌 바탕화면 도우미'
    $w.FormBorderStyle = 'None'
    $w.ShowInTaskbar = $false
    $w.TopMost = $true
    $w.StartPosition = 'Manual'
    $w.Size = [Drawing.Size]::new(240, 185)
    $w.BackColor = [Drawing.Color]::Magenta
    $w.TransparencyKey = [Drawing.Color]::Magenta
    $w.Font = [Drawing.Font]::new('Malgun Gothic', 8.5)

    $area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $w.Location = [Drawing.Point]::new(($area.Right - $w.Width - 18), ($area.Bottom - $w.Height - 12))

    # 말풍선 라벨
    $bubble = [Windows.Forms.Label]::new()
    $bubble.Location = [Drawing.Point]::new(6, 4)
    $bubble.Size = [Drawing.Size]::new(228, 62)
    $bubble.BackColor = [Drawing.Color]::FromArgb(255, 255, 250)
    $bubble.ForeColor = [Drawing.Color]::FromArgb(31, 41, 55)
    $bubble.BorderStyle = 'FixedSingle'
    $bubble.Padding = [Windows.Forms.Padding]::new(8, 6, 8, 6)
    $bubble.TextAlign = 'MiddleLeft'
    $bubble.Cursor = [Windows.Forms.Cursors]::Hand

    # 모찌 캐릭터 이미지 (Base64 메모리 로드)
    $bytes = [Convert]::FromBase64String($script:MochiPngBase64)
    $ms = [IO.MemoryStream]::new($bytes)
    $srcImg = [Drawing.Image]::FromStream($ms)
    $bmp = [Drawing.Bitmap]::new($srcImg)
    $srcImg.Dispose(); $ms.Dispose()

    $pic = [Windows.Forms.PictureBox]::new()
    $pic.Image = $bmp
    $pic.SizeMode = 'Zoom'
    $pic.Size = [Drawing.Size]::new(108, 108)
    $pic.Location = [Drawing.Point]::new(124, 72)
    $pic.BackColor = [Drawing.Color]::Magenta
    $pic.Cursor = [Windows.Forms.Cursors]::Hand

    # 우클릭 메뉴
    $menu = [Windows.Forms.ContextMenuStrip]::new()
    [void]$menu.Items.Add('바탕화면 지금 정리하기', $null, { Start-DesktopQuickScan })
    [void]$menu.Items.Add('바탕화면 상태 다시 확인', $null, {
        $s = Get-DesktopCleanSummary
        Show-WidgetBubble ("지금 바탕화면에 파일 $($s.FileCount)개예요.`n버전·중복 후보: $($s.ExtraVersions)개 (클릭해 정리)") $true
    })
    [void]$menu.Items.Add('-')
    [void]$menu.Items.Add('잔소리 빈도: 조용히 (하루 1회)', $null, { $script:DesktopNagBudget = 1; Show-WidgetBubble '알겠어요, 하루 1번만 조용히 말할게요.' $false })
    [void]$menu.Items.Add('잔소리 빈도: 보통 (하루 3회)', $null, { $script:DesktopNagBudget = 3; Show-WidgetBubble '보통 빈도(하루 3회)로 지켜볼게요!' $false })
    [void]$menu.Items.Add('잔소리 빈도: 적극적 (하루 6회)', $null, { $script:DesktopNagBudget = 6; Show-WidgetBubble '좋아요! 파일 쌓일 때마다 챙겨드릴게요!' $true })
    [void]$menu.Items.Add('-')
    [void]$menu.Items.Add('위젯 숨기기', $null, { Stop-DesktopWidget })
    $pic.ContextMenuStrip = $menu
    $bubble.ContextMenuStrip = $menu

    # 드래그 이동 + 클릭 시 정리 창 열기
    $drag = @{ Down=$false; Moved=$false; StartX=0; StartY=0 }
    $pic.Add_MouseDown({ param($s,$e) if($e.Button -eq 'Left'){ $drag.Down=$true; $drag.Moved=$false; $drag.StartX=$e.X; $drag.StartY=$e.Y } })
    $pic.Add_MouseMove({ param($s,$e)
        if($drag.Down){
            $dx = $e.X - $drag.StartX; $dy = $e.Y - $drag.StartY
            if ([math]::Abs($dx) -gt 4 -or [math]::Abs($dy) -gt 4) { $drag.Moved = $true }
            if ($drag.Moved) { $w.Left += $dx; $w.Top += $dy }
        }
    })
    $pic.Add_MouseUp({ param($s,$e)
        if($e.Button -eq 'Left'){
            $wasMoved = $drag.Moved; $drag.Down = $false
            if (-not $wasMoved) { Start-DesktopQuickScan }
        }
    })
    $bubble.Add_Click({ Start-DesktopQuickScan })

    # 깡총 애니메이션 + 말풍선 자동 숨김 타이머
    $timer = [Windows.Forms.Timer]::new(); $timer.Interval = 90
    $tag = @{ Bubble=$bubble; Pic=$pic; Image=$bmp; Timer=$timer; HopStep=0; BaseTop=72; HideAt=(Get-Date).AddSeconds(10) }
    $w.Tag = $tag
    $timer.Add_Tick({
        if (-not $script:DesktopWidget -or $script:DesktopWidget.IsDisposed) { return }
        $tg = $script:DesktopWidget.Tag
        if ($tg.HopStep -gt 0) {
            $offsets = @(0, -10, -14, -8, -12, -4, 0)
            $tg.Pic.Top = $tg.BaseTop + $offsets[$tg.HopStep]
            $tg.HopStep--
        } else { $tg.Pic.Top = $tg.BaseTop }
        if ($tg.Bubble.Visible -and (Get-Date) -gt $tg.HideAt) { $tg.Bubble.Visible = $false }
    })
    $timer.Start()

    $w.Controls.AddRange(@($bubble, $pic))
    $w.Add_FormClosed({ Stop-DesktopWidget })
    $script:DesktopWidget = $w
    $w.Show()

    # 실시간 바탕화면 감시 시작
    $fsw = [IO.FileSystemWatcher]::new($desk)
    $fsw.IncludeSubdirectories = $false
    $fsw.NotifyFilter = [IO.NotifyFilters]::FileName
    $fsw.Add_Created({
        param($sender, $e)
        try {
            $name = $e.Name
            $ext = ([IO.Path]::GetExtension($name)).ToLowerInvariant()
            if ($ext -in @('.lnk','.url','.ini','.tmp','.crdownload','.part') -or $name.StartsWith('~$') -or $name.StartsWith('.')) { return }
            $today = Get-Date -Format 'yyyy-MM-dd'
            if ($script:DesktopNagDate -ne $today) { $script:DesktopNagDate = $today; $script:DesktopNagCount = 0 }
            if ($script:DesktopNagCount -ge $script:DesktopNagBudget) { return }
            $script:DesktopNagCount++
            $s = Get-DesktopCleanSummary
            if ($s.ExtraVersions -gt 0) {
                Show-WidgetBubble ("새 파일 '$name' 발견!`n비슷한 버전 파일이 $($s.ExtraVersions)개 쌓였어요. 정리할까요?") $true
            } else {
                Show-WidgetBubble ("또 바탕화면에 '$name' 놓으셨네요.`n지금 총 $($s.FileCount)개예요. 클릭하면 정리해 드려요!") $true
            }
        } catch {}
    })
    $fsw.EnableRaisingEvents = $true
    $script:DesktopWatcher = $fsw

    $initSum = Get-DesktopCleanSummary
    Show-WidgetBubble ("안녕! 모찌가 바탕화면을 지켜볼게요.`n현재 파일 $($initSum.FileCount)개 (버전 후보 $($initSum.ExtraVersions)개)") $true
}

function Toggle-DesktopWidget {
    if ($script:DesktopWidget -and -not $script:DesktopWidget.IsDisposed) {
        Stop-DesktopWidget
        Set-Status '바탕화면 잔소리 위젯을 닫았습니다.'
    } else {
        Show-DesktopWidget
        Set-Status '바탕화면 잔소리 위젯이 우측 하단에서 실행 중입니다. (우클릭으로 설정)'
    }
}

# =====================================================================
# v2.2 오프라인 라이선스 (RSA-2048 공개키 검증 + PC 기기 코드 귀속 + 실명 워터마크)
# =====================================================================
$script:LicensePublicKeyXml = '<RSAKeyValue><Modulus>uH8MFMXxwVWXw3NjvhMSXD8r/HkXesEVqjjReaQzzEIN+QKCNFDmAci+4Hh0RkDQfjaN5Xl2DZ/AZEGNOq4FLso4Lc/kJedXQUyT6Q6HA5lck8OMpK8DnKDkQq3FTsDa5S4zFYLIzWjVuzG2PHaFtW0ZZtq+Yk00Vsv6f06YWzQkykje7InTxm45q3y+8GfdwOI3GXsY7eV4DVIE2PniTeZuQzCGc0iBKLZhirV5/esabgflWyICgldOZWBIdqpjQPWoKjgko8OEpp6fEZvhM/dUUK7J1WrCeNBscChqXL+0wO7i9WR8pTwaflGezJQ2Sk5TtnXH/zq7ihNLXXNW9w==</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
$script:LicenseState = $null
$script:CachedDeviceCode = $null

function Get-LicenseFilePath {
    $dir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'OfflineFileCleaner'
    return (Join-Path $dir 'license.key')
}

function Get-DeviceCode {
    if ($script:CachedDeviceCode) { return $script:CachedDeviceCode }
    $volSerial = ''
    try {
        $sysDrive = ([IO.Path]::GetPathRoot($env:SystemRoot)).TrimEnd('\')
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='" + $sysDrive + "'") -ErrorAction SilentlyContinue
        if ($disk -and $disk.VolumeSerialNumber) { $volSerial = [string]$disk.VolumeSerialNumber }
    } catch {}
    if (-not $volSerial) {
        try {
            $rk = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
            if ($rk) { $volSerial = [string]$rk.GetValue('MachineGuid'); $rk.Dispose() }
        } catch {}
    }
    $raw = ($volSerial + '|' + $env:COMPUTERNAME + '|' + $env:USERNAME).ToUpperInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($raw)) } finally { $sha.Dispose() }
    $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $chars = New-Object char[] 12
    for ($i = 0; $i -lt 12; $i++) { $chars[$i] = $alphabet[$bytes[$i] % $alphabet.Length] }
    $s = -join $chars
    $script:CachedDeviceCode = $s.Substring(0,4) + '-' + $s.Substring(4,4) + '-' + $s.Substring(8,4)
    return $script:CachedDeviceCode
}

function ConvertFrom-Base64Url([string]$s) {
    $clean = ($s -replace '\s','').Replace('-','+').Replace('_','/')
    switch ($clean.Length % 4) {
        2 { $clean += '==' }
        3 { $clean += '=' }
    }
    return [Convert]::FromBase64String($clean)
}

function Get-ExpectedShortLicense([string]$DeviceCode) {
    $norm = ($DeviceCode -replace '[^A-Za-z0-9]','').ToUpperInvariant()
    $hmac = [Security.Cryptography.HMACSHA256]::new([Text.Encoding]::UTF8.GetBytes('OFC-V3-OFFLINE-2026-K9M4P7'))
    try { $digest = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($norm + '|PRO|V3')) } finally { $hmac.Dispose() }
    $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $chars = New-Object char[] 16
    for ($i = 0; $i -lt 16; $i++) { $chars[$i] = $alphabet[$digest[$i] % 32] }
    $s = -join $chars
    return 'FC3-' + $s.Substring(0,4) + '-' + $s.Substring(4,4) + '-' + $s.Substring(8,4) + '-' + $s.Substring(12,4)
}

function Test-OfflineLicense([string]$Code, [string]$ExpectedDevice = '') {
    $dev = if ($ExpectedDevice) { $ExpectedDevice.Trim().ToUpperInvariant() } else { Get-DeviceCode }
    if ([string]::IsNullOrWhiteSpace($Code)) {
        return [pscustomobject]@{ Valid=$false; Reason='라이선스 코드가 비어 있습니다.'; Name=''; Email=''; Org=''; Device=''; Expires='' }
    }
    $trimmed = ($Code -replace '\s','').ToUpperInvariant()
    # v2.5 짧은 수기 입력용 16자리 라이선스 키 (FC3-XXXX-XXXX-XXXX-XXXX)
    if ($trimmed.StartsWith('FC3-') -or $trimmed.StartsWith('FC3')) {
        $normInput = $trimmed -replace '[^A-Z0-9]',''
        $expected = Get-ExpectedShortLicense $dev
        $normExpected = $expected -replace '[^A-Z0-9]',''
        if ($normInput -eq $normExpected) {
            return [pscustomobject]@{ Valid=$true; Reason='정식 라이선스 인증 완료'; Name=$env:USERNAME; Email='1PC 정식판'; Org=''; Device=$dev; Expires='영구' }
        }
        return [pscustomobject]@{ Valid=$false; Reason=('이 PC의 기기 코드(' + $dev + ')와 일치하지 않거나 잘못된 코드입니다.'); Name=''; Email=''; Org=''; Device=''; Expires='' }
    }
    $trimmedRaw = ($Code -replace '\s','')
    $parts = $trimmedRaw.Split('.')
    if ($parts.Length -ne 3 -or $parts[0] -ne 'FC2') {
        return [pscustomobject]@{ Valid=$false; Reason='올바른 라이선스 코드 형식이 아닙니다. (FC3-XXXX-XXXX-XXXX-XXXX)'; Name=''; Email=''; Org=''; Device=''; Expires='' }
    }
    try {
        $payloadBytes = ConvertFrom-Base64Url $parts[1]
        $sigBytes = ConvertFrom-Base64Url $parts[2]
        $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new()
        try {
            $rsa.FromXmlString($script:LicensePublicKeyXml)
            $ok = $rsa.VerifyData($payloadBytes, [Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'), $sigBytes)
        } finally { $rsa.Dispose() }
        if (-not $ok) {
            return [pscustomobject]@{ Valid=$false; Reason='서명 검증에 실패했습니다. 코드가 위변조되었거나 잘못되었습니다.'; Name=''; Email=''; Org=''; Device=''; Expires='' }
        }
        $jsonText = [Text.Encoding]::UTF8.GetString($payloadBytes)
        $obj = $jsonText | ConvertFrom-Json
        $licDev = ([string]$obj.d).Trim().ToUpperInvariant()
        if ($licDev -ne $dev) {
            return [pscustomobject]@{ Valid=$false; Reason=('이 PC의 기기 코드(' + $dev + ')와 일치하지 않습니다. 다른 PC용 라이선스입니다.'); Name=[string]$obj.n; Email=[string]$obj.e; Org=[string]$obj.o; Device=$licDev; Expires=[string]$obj.x }
        }
        $expStr = [string]$obj.x
        if ($expStr) {
            $expDate = [datetime]::ParseExact($expStr, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            if ((Get-Date).Date -gt $expDate.Date) {
                return [pscustomobject]@{ Valid=$false; Reason=('라이선스 유효기간(' + $expStr + ')이 만료되었습니다.'); Name=[string]$obj.n; Email=[string]$obj.e; Org=[string]$obj.o; Device=$licDev; Expires=$expStr }
            }
        }
        return [pscustomobject]@{ Valid=$true; Reason='정식 라이선스 인증 완료'; Name=[string]$obj.n; Email=[string]$obj.e; Org=[string]$obj.o; Device=$licDev; Expires=$expStr }
    } catch {
        return [pscustomobject]@{ Valid=$false; Reason=('라이선스 해석 오류: ' + $_.Exception.Message); Name=''; Email=''; Org=''; Device=''; Expires='' }
    }
}

function Get-LicenseWatermark {
    return 'KleanDesk 업무망 파일정리 도우미 (오픈소스 - github.com/parktaejun-dev/kleandesk)'
}

function Update-LicenseTitle {
    if (-not $form) { return }
    if ($script:LicenseState -and $script:LicenseState.Valid) {
        $form.Text = ('업무망 파일정리 도우미 ' + $script:AppVersion + ' - 등록: ' + $script:LicenseState.Name + ' (' + $script:LicenseState.Email + ')')
    } else {
        $form.Text = ('업무망 파일정리 도우미 ' + $script:AppVersion + ' [무료판 - 기본 정리 무제한]')
    }
}

function Load-OfflineLicense {
    $path = Get-LicenseFilePath
    if ([IO.File]::Exists($path)) {
        try {
            $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
            $script:LicenseState = Test-OfflineLicense $raw
        } catch {
            $script:LicenseState = [pscustomobject]@{ Valid=$false; Reason='라이선스 파일 읽기 실패'; Name=''; Email=''; Org=''; Device=''; Expires='' }
        }
    } else {
        $script:LicenseState = [pscustomobject]@{ Valid=$false; Reason='미등록 체험판'; Name=''; Email=''; Org=''; Device=''; Expires='' }
    }
    Update-LicenseTitle
    return $script:LicenseState
}

function Save-OfflineLicense([string]$Code) {
    $res = Test-OfflineLicense $Code
    if (-not $res.Valid) { return $res }
    $path = Get-LicenseFilePath
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, ($Code -replace '\s',''), [Text.UTF8Encoding]::new($false))
    $script:LicenseState = $res
    Update-LicenseTitle
    return $res
}

function Show-LicenseDialog([string]$BlockedFeature = '') {
    $devCode = Get-DeviceCode
    $dlg = [Windows.Forms.Form]::new()
    $dlg.Text = '정식 라이선스 등록 (오프라인 기기 인증)'; $dlg.Size = '580,310'; $dlg.StartPosition = 'CenterScreen'; $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false
    $dlg.Font = [Drawing.Font]::new('Malgun Gothic', 9)

    $lblTop = [Windows.Forms.Label]::new(); $lblTop.Location = '16,14'; $lblTop.Size = '535,52'
    $prefix = if ($BlockedFeature) { "[$BlockedFeature] 기능은 정식판(4,900원, 1PC 영구) 등록 후 사용할 수 있습니다. 기본 파일 정리는 무료 무제한입니다.`n" } else { "기본 파일 정리는 무료이며, 인수인계 패키지 / PC 백업·복원 / 보고서 저장은 정식판에서 해금됩니다.`n" }
    $lblTop.Text = $prefix + "1) 아래 [기기 코드]를 확인해 발급 페이지에 입력 -> 2) 짧은 해제 코드(FC3-XXXX-XXXX-XXXX-XXXX) 입력"

    $lDev = [Windows.Forms.Label]::new(); $lDev.Text = '이 PC의 기기 코드'; $lDev.Location = '16,76'; $lDev.Size = '120,22'
    $tDev = [Windows.Forms.TextBox]::new(); $tDev.Location = '140,73'; $tDev.Size = '275,26'; $tDev.ReadOnly = $true; $tDev.Text = $devCode; $tDev.Font = [Drawing.Font]::new('Consolas', 11, [Drawing.FontStyle]::Bold)
    $bCopy = [Windows.Forms.Button]::new(); $bCopy.Text = '기기 코드 복사'; $bCopy.Location = '425,71'; $bCopy.Size = '120,28'

    $lCur = [Windows.Forms.Label]::new(); $lCur.Location = '16,110'; $lCur.Size = '530,22'; $lCur.ForeColor = [Drawing.Color]::FromArgb(30, 64, 175)
    $lCur.Text = '현재 상태: ' + (Get-LicenseWatermark)

    $lKey = [Windows.Forms.Label]::new(); $lKey.Text = '발급받은 라이선스 코드 (예: FC3-XXXX-XXXX-XXXX-XXXX)'; $lKey.Location = '16,142'; $lKey.Size = '420,22'
    $tKey = [Windows.Forms.TextBox]::new(); $tKey.Location = '16,166'; $tKey.Size = '530,30'; $tKey.Font = [Drawing.Font]::new('Consolas', 12, [Drawing.FontStyle]::Bold)

    $bAct = [Windows.Forms.Button]::new(); $bAct.Text = '라이선스 등록'; $bAct.Location = '280,218'; $bAct.Size = '130,34'
    $bCls = [Windows.Forms.Button]::new(); $bCls.Text = '닫기'; $bCls.Location = '418,218'; $bCls.Size = '128,34'

    $bCopy.Add_Click({ [Windows.Forms.Clipboard]::SetText($devCode); Show-Msg ('기기 코드를 복사했습니다: ' + $devCode) })
    $bCls.Add_Click({ $dlg.Close() })
    $bAct.Add_Click({
        $res = Save-OfflineLicense $tKey.Text
        if ($res.Valid) {
            $lCur.Text = '현재 상태: ' + (Get-LicenseWatermark)
            Show-Msg ("정식 라이선스가 등록되었습니다.`n`n" + (Get-LicenseWatermark) + "`n유효기간: " + $res.Expires)
            $dlg.DialogResult = 'OK'
            $dlg.Close()
        } else {
            Show-Msg ('인증 실패: ' + $res.Reason) 'Error'
        }
    })

    $dlg.Controls.AddRange(@($lblTop,$lDev,$tDev,$bCopy,$lCur,$lKey,$tKey,$bAct,$bCls))
    $r = (Show-ModalDialog $dlg)
    $dlg.Dispose()
    return ($r -eq 'OK')
}

function Assert-LicensedAction([string]$FeatureName) {
    return $true
}

# =====================================================================
# v2.1 확장 기능: A) 개인정보·민감정보 점검 / B) 인수인계 패키지 / C) 문서 Diff 비교
# =====================================================================
$script:SensitiveDocExts = @('.txt','.csv','.md','.log','.docx','.xlsx','.pptx','.hwpx','.hwp','.pdf')

function Mask-SensitiveValue([string]$kind, [string]$val) {
    if (-not $val) { return '' }
    switch ($kind) {
        '주민·외국인번호' {
            $digits = $val -replace '[^0-9]', ''
            if ($digits.Length -ge 7) { return $digits.Substring(0, 6) + '-' + $digits.Substring(6, 1) + '******' }
            return '******-*******'
        }
        '휴대폰번호' {
            $digits = $val -replace '[^0-9]', ''
            if ($digits.Length -ge 10) { return $digits.Substring(0, 3) + '-****-' + $digits.Substring($digits.Length - 4) }
            return '010-****-****'
        }
        '이메일' {
            $parts = $val.Split('@')
            if ($parts.Length -eq 2) {
                $id = $parts[0]
                $head = if ($id.Length -gt 2) { $id.Substring(0, 2) } else { $id.Substring(0, 1) }
                return $head + '***@' + $parts[1]
            }
            return '***@***'
        }
        default {
            if ($val.Length -gt 6) { return $val.Substring(0, 3) + '****' + $val.Substring($val.Length - 2) }
            return '******'
        }
    }
}

function Scan-SensitiveText([string]$text) {
    $hits = [Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($text)) { return @() }

    # 1) 주민등록번호 / 외국인등록번호 (월 01-12, 일 01-31 기본 검증)
    $rrnMatches = [regex]::Matches($text, '(?<![0-9])(\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])-[1-8]\d{6}(?![0-9])')
    if ($rrnMatches.Count -gt 0) {
        $hits.Add([pscustomobject]@{ Kind='주민·외국인번호'; Count=$rrnMatches.Count; Sample=(Mask-SensitiveValue '주민·외국인번호' $rrnMatches[0].Value) })
    }

    # 2) 휴대폰 번호
    $phoneMatches = [regex]::Matches($text, '(?<![0-9])01[016789][-\s]?\d{3,4}[-\s]?\d{4}(?![0-9])')
    if ($phoneMatches.Count -gt 0) {
        $hits.Add([pscustomobject]@{ Kind='휴대폰번호'; Count=$phoneMatches.Count; Sample=(Mask-SensitiveValue '휴대폰번호' $phoneMatches[0].Value) })
    }

    # 3) 계좌번호 의심 (은행 키워드 30자 이내 숫자-하이픈 패턴)
    $acctMatches = [regex]::Matches($text, '(?:국민|신한|우리|하나|농협|기업|카카오뱅크|토스뱅크|우체국|수협|부산|대구|광주|전북|경남|SC제일|씨티|계좌)[^\r\n]{0,24}?([0-9]{2,6}-[0-9]{2,6}-[0-9]{2,7}(?:-[0-9]{1,4})?)')
    if ($acctMatches.Count -gt 0) {
        $hits.Add([pscustomobject]@{ Kind='계좌번호의심'; Count=$acctMatches.Count; Sample=(Mask-SensitiveValue '계좌번호의심' $acctMatches[0].Groups[1].Value) })
    }

    # 4) 이메일 주소
    $mailMatches = [regex]::Matches($text, '(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{2,}@[A-Za-z0-9.-]+\.[A-Za-z]{2,}(?![A-Za-z0-9._%+-])')
    if ($mailMatches.Count -gt 0) {
        $hits.Add([pscustomobject]@{ Kind='이메일'; Count=$mailMatches.Count; Sample=(Mask-SensitiveValue '이메일' $mailMatches[0].Value) })
    }

    return @($hits)
}

function Find-SensitiveInfo {
    $ctx = Start-Template '개인정보·민감정보 점검' '문서(HWP·HWPX·DOCX·XLSX·PPTX·PDF·TXT·CSV) 본문에서 주민번호·휴대폰·계좌·이메일 패턴을 오프라인으로 점검합니다. 결과에는 마스킹된 예시만 표시하며 자동 체크하지 않습니다. [목록 저장]으로 감사 증빙 CSV를 저장할 수 있습니다.'
    if (-not $ctx) { return }
    $scanned = 0; $detected = 0; $failed = 0
    foreach ($f in $ctx.Scan.Files) {
        Pulse ('개인정보 점검 중: ' + $f.Name)
        if ($script:SensitiveDocExts -notcontains $f.Extension.ToLower()) { continue }
        $scanned++
        try {
            $docText = Read-DocumentText $f
            $hits = @(Scan-SensitiveText $docText)
            if ($hits.Count -gt 0) {
                $detected++
                $hasHigh = (@($hits | Where-Object { $_.Kind -eq '주민·외국인번호' -or $_.Kind -eq '계좌번호의심' }).Count -gt 0)
                $grp = if ($hasHigh) { '주의 · 고유식별/금융' } else { '검토 · 연락처/이메일' }
                $summary = (@($hits | ForEach-Object { '{0} {1}건({2})' -f $_.Kind, $_.Count, $_.Sample }) -join ', ')
                Add-Row $false $grp $f ('점검 필요 - ' + $summary) ''
            }
        } catch [OperationCanceledException] { throw } catch { $failed++ }
    }
    End-Template ('문서 {0:N0}개 점검 완료 · 민감정보 의심 {1:N0}개 · 본문 읽기 실패 {2:N0}개. [목록 저장]으로 점검표(CSV)를 저장하세요.' -f $scanned, $detected, $failed)
}

function ConvertTo-HtmlSafe([string]$s) {
    if ($null -eq $s) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($s)
}

function ConvertTo-XmlSafe([string]$s) {
    if ($null -eq $s) { return '' }
    return [Security.SecurityElement]::Escape($s)
}

function Export-HandoverHwpx(
    [string]$OutPath,
    [string]$Title,
    [string]$Dept,
    [string]$Owner,
    [string]$Receiver,
    [string]$Approver,
    [string]$SrcFull,
    [string]$TodayKo,
    [string]$SummaryLine,
    $Records
) {
    Add-Type -AssemblyName System.IO.Compression -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    $xmlDecl = '<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>'

    $versionXml = $xmlDecl + "`r`n" + '<hv:HCFVersion xmlns:hv="http://www.hancom.co.kr/hwpml/2011/version" tagetApplication="WORDPROCESSOR" major="5" minor="1" micro="1" buildNumber="0" os="1" xmlVersion="1.5" application="Hancom Office Hangul" appVersion="11, 0, 0, 0"/>'

    $containerXml = @"
$xmlDecl
<ocf:container xmlns:ocf="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:hpf="http://www.hancom.co.kr/schema/2011/hpf">
  <ocf:rootfiles>
    <ocf:rootfile full-path="Contents/content.hpf" media-type="application/hwpml-package+xml"/>
  </ocf:rootfiles>
</ocf:container>
"@

    $hpfXml = @"
$xmlDecl
<opf:package xmlns:ha="http://www.hancom.co.kr/hwpml/2011/app" xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" xmlns:hp10="http://www.hancom.co.kr/hwpml/2016/paragraph" xmlns:hs="http://www.hancom.co.kr/hwpml/2011/section" xmlns:hc="http://www.hancom.co.kr/hwpml/2011/core" xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head" xmlns:hhs="http://www.hancom.co.kr/hwpml/2011/history" xmlns:hm="http://www.hancom.co.kr/hwpml/2011/master-page" xmlns:hpf="http://www.hancom.co.kr/schema/2011/hpf" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf/" version="" unique-identifier="" id="">
  <opf:metadata>
    <opf:title>$(ConvertTo-XmlSafe $Title)</opf:title>
    <opf:language>ko</opf:language>
    <opf:meta name="creator" content="text">$(ConvertTo-XmlSafe $Owner)</opf:meta>
  </opf:metadata>
  <opf:manifest>
    <opf:item id="header" href="Contents/header.xml" media-type="application/xml"/>
    <opf:item id="section0" href="Contents/section0.xml" media-type="application/xml"/>
  </opf:manifest>
  <opf:spine>
    <opf:itemref idref="header" linear="yes"/>
    <opf:itemref idref="section0" linear="yes"/>
  </opf:spine>
</opf:package>
"@

    $langs = @('HANGUL','LATIN','HANJA','JAPANESE','OTHER','SYMBOL','USER')
    $ffSb = [Text.StringBuilder]::new()
    [void]$ffSb.AppendLine('<hh:fontfaces itemCnt="7">')
    foreach ($lg in $langs) {
        [void]$ffSb.AppendLine("  <hh:fontface lang=`"$lg`" fontCnt=`"1`"><hh:font id=`"0`" face=`"맑은 고딕`" type=`"TTF`" isEmbedded=`"0`"/></hh:fontface>")
    }
    [void]$ffSb.AppendLine('</hh:fontfaces>')

    $headerXml = @"
$xmlDecl
<hh:head xmlns:ha="http://www.hancom.co.kr/hwpml/2011/app" xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" xmlns:hp10="http://www.hancom.co.kr/hwpml/2016/paragraph" xmlns:hs="http://www.hancom.co.kr/hwpml/2011/section" xmlns:hc="http://www.hancom.co.kr/hwpml/2011/core" xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head" xmlns:hhs="http://www.hancom.co.kr/hwpml/2011/history" xmlns:hm="http://www.hancom.co.kr/hwpml/2011/master-page" xmlns:hpf="http://www.hancom.co.kr/schema/2011/hpf" version="1.4" secCnt="1">
  <hh:beginNum page="1" footnote="1" endnote="1" pic="1" tbl="1" equation="1"/>
  <hh:refList>
$($ffSb.ToString())    <hh:borderFills itemCnt="4">
      <hh:borderFill id="1" threeD="0" shadow="0" centerLine="NONE" breakCellSeparateLine="0">
        <hh:slash type="NONE" Crooked="0" isCounter="0"/><hh:backSlash type="NONE" Crooked="0" isCounter="0"/>
        <hh:leftBorder type="NONE" width="0.1 mm" color="#000000"/><hh:rightBorder type="NONE" width="0.1 mm" color="#000000"/>
        <hh:topBorder type="NONE" width="0.1 mm" color="#000000"/><hh:bottomBorder type="NONE" width="0.1 mm" color="#000000"/>
        <hh:diagonal type="SOLID" width="0.1 mm" color="#000000"/>
      </hh:borderFill>
      <hh:borderFill id="2" threeD="0" shadow="0" centerLine="NONE" breakCellSeparateLine="0">
        <hh:slash type="NONE" Crooked="0" isCounter="0"/><hh:backSlash type="NONE" Crooked="0" isCounter="0"/>
        <hh:leftBorder type="NONE" width="0.1 mm" color="#000000"/><hh:rightBorder type="NONE" width="0.1 mm" color="#000000"/>
        <hh:topBorder type="SOLID" width="0.4 mm" color="#111111"/><hh:bottomBorder type="SOLID" width="0.4 mm" color="#111111"/>
        <hh:diagonal type="SOLID" width="0.1 mm" color="#000000"/>
      </hh:borderFill>
      <hh:borderFill id="3" threeD="0" shadow="0" centerLine="NONE" breakCellSeparateLine="0">
        <hh:slash type="NONE" Crooked="0" isCounter="0"/><hh:backSlash type="NONE" Crooked="0" isCounter="0"/>
        <hh:leftBorder type="SOLID" width="0.12 mm" color="#333333"/><hh:rightBorder type="SOLID" width="0.12 mm" color="#333333"/>
        <hh:topBorder type="SOLID" width="0.12 mm" color="#333333"/><hh:bottomBorder type="SOLID" width="0.12 mm" color="#333333"/>
        <hh:diagonal type="SOLID" width="0.1 mm" color="#000000"/>
        <hc:fillBrush><hc:winBrush faceColor="#FFFFFF" hatchColor="#999999" alpha="0"/></hc:fillBrush>
      </hh:borderFill>
      <hh:borderFill id="4" threeD="0" shadow="0" centerLine="NONE" breakCellSeparateLine="0">
        <hh:slash type="NONE" Crooked="0" isCounter="0"/><hh:backSlash type="NONE" Crooked="0" isCounter="0"/>
        <hh:leftBorder type="SOLID" width="0.12 mm" color="#333333"/><hh:rightBorder type="SOLID" width="0.12 mm" color="#333333"/>
        <hh:topBorder type="SOLID" width="0.12 mm" color="#333333"/><hh:bottomBorder type="SOLID" width="0.12 mm" color="#333333"/>
        <hh:diagonal type="SOLID" width="0.1 mm" color="#000000"/>
        <hc:fillBrush><hc:winBrush faceColor="#E9ECEF" hatchColor="#999999" alpha="0"/></hc:fillBrush>
      </hh:borderFill>
    </hh:borderFills>
    <hh:charProperties itemCnt="5">
      <hh:charPr id="0" height="1000" textColor="#111111" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1"><hh:fontRef hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:ratio hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:spacing hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:relSz hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:offset hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/></hh:charPr>
      <hh:charPr id="1" height="1600" textColor="#111111" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1"><hh:fontRef hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:ratio hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:spacing hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:relSz hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:offset hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:bold/></hh:charPr>
      <hh:charPr id="2" height="1100" textColor="#111111" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1"><hh:fontRef hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:ratio hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:spacing hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:relSz hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:offset hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:bold/></hh:charPr>
      <hh:charPr id="3" height="900" textColor="#111111" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1"><hh:fontRef hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:ratio hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:spacing hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:relSz hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:offset hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:bold/></hh:charPr>
      <hh:charPr id="4" height="850" textColor="#111111" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1"><hh:fontRef hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:ratio hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:spacing hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/><hh:relSz hangul="100" latin="100" hanja="100" japanese="100" other="100" symbol="100" user="100"/><hh:offset hangul="0" latin="0" hanja="0" japanese="0" other="0" symbol="0" user="0"/></hh:charPr>
    </hh:charProperties>
    <hh:tabProperties itemCnt="1">
      <hh:tabPr id="0" autoTabLeft="0" autoTabRight="0"/>
    </hh:tabProperties>
    <hh:numberings itemCnt="1">
      <hh:numbering id="1" start="0"><hh:paraHead start="1" level="1" align="LEFT" useInstWidth="1" autoIndent="1" widthAdjust="0" textOffsetType="PERCENT" textOffset="50" numFormat="DIGIT" charPrIDRef="4294967295" checkable="0">^1.</hh:paraHead></hh:numbering>
    </hh:numberings>
    <hh:paraProperties itemCnt="5">
      <hh:paraPr id="0" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0"><hh:align horizontal="LEFT" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/><hh:breakSetting breakLatinWord="KEEP_WORD" breakNonLatinWord="KEEP_WORD" widowOrphan="0" keepWithNext="0" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/><hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin><hc:intent value="0" unit="HWPUNIT"/><hc:left value="0" unit="HWPUNIT"/><hc:right value="0" unit="HWPUNIT"/><hc:prev value="0" unit="HWPUNIT"/><hc:next value="0" unit="HWPUNIT"/></hh:margin><hh:lineSpacing type="PERCENT" value="145" unit="HWPUNIT"/><hh:border borderFillIDRef="1" offsetLeft="0" offsetRight="0" offsetTop="0" offsetBottom="0" connect="0" ignoreMargin="0"/></hh:paraPr>
      <hh:paraPr id="1" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0"><hh:align horizontal="CENTER" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/><hh:breakSetting breakLatinWord="KEEP_WORD" breakNonLatinWord="KEEP_WORD" widowOrphan="0" keepWithNext="0" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/><hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin><hc:intent value="0" unit="HWPUNIT"/><hc:left value="0" unit="HWPUNIT"/><hc:right value="0" unit="HWPUNIT"/><hc:prev value="400" unit="HWPUNIT"/><hc:next value="240" unit="HWPUNIT"/></hh:margin><hh:lineSpacing type="PERCENT" value="145" unit="HWPUNIT"/><hh:border borderFillIDRef="1" offsetLeft="0" offsetRight="0" offsetTop="0" offsetBottom="0" connect="0" ignoreMargin="0"/></hh:paraPr>
      <hh:paraPr id="2" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0"><hh:align horizontal="RIGHT" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/><hh:breakSetting breakLatinWord="KEEP_WORD" breakNonLatinWord="KEEP_WORD" widowOrphan="0" keepWithNext="0" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/><hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin><hc:intent value="0" unit="HWPUNIT"/><hc:left value="0" unit="HWPUNIT"/><hc:right value="0" unit="HWPUNIT"/><hc:prev value="0" unit="HWPUNIT"/><hc:next value="0" unit="HWPUNIT"/></hh:margin><hh:lineSpacing type="PERCENT" value="140" unit="HWPUNIT"/><hh:border borderFillIDRef="1" offsetLeft="0" offsetRight="0" offsetTop="0" offsetBottom="0" connect="0" ignoreMargin="0"/></hh:paraPr>
      <hh:paraPr id="3" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0"><hh:align horizontal="CENTER" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/><hh:breakSetting breakLatinWord="KEEP_WORD" breakNonLatinWord="KEEP_WORD" widowOrphan="0" keepWithNext="0" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/><hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin><hc:intent value="0" unit="HWPUNIT"/><hc:left value="0" unit="HWPUNIT"/><hc:right value="0" unit="HWPUNIT"/><hc:prev value="250" unit="HWPUNIT"/><hc:next value="450" unit="HWPUNIT"/></hh:margin><hh:lineSpacing type="PERCENT" value="150" unit="HWPUNIT"/><hh:border borderFillIDRef="2" offsetLeft="0" offsetRight="0" offsetTop="220" offsetBottom="220" connect="0" ignoreMargin="0"/></hh:paraPr>
      <hh:paraPr id="4" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0"><hh:align horizontal="LEFT" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/><hh:breakSetting breakLatinWord="KEEP_WORD" breakNonLatinWord="KEEP_WORD" widowOrphan="0" keepWithNext="1" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/><hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin><hc:intent value="0" unit="HWPUNIT"/><hc:left value="0" unit="HWPUNIT"/><hc:right value="0" unit="HWPUNIT"/><hc:prev value="650" unit="HWPUNIT"/><hc:next value="180" unit="HWPUNIT"/></hh:margin><hh:lineSpacing type="PERCENT" value="145" unit="HWPUNIT"/><hh:border borderFillIDRef="1" offsetLeft="0" offsetRight="0" offsetTop="0" offsetBottom="0" connect="0" ignoreMargin="0"/></hh:paraPr>
    </hh:paraProperties>
    <hh:styles itemCnt="1">
      <hh:style id="0" type="PARA" name="바탕글" engName="Normal" paraPrIDRef="0" charPrIDRef="0" nextStyleIDRef="0" langID="1042" lockForm="0"/>
    </hh:styles>
  </hh:refList>
</hh:head>
"@

    # Helper to build OWPML table cell
    $mkCell = {
        param([string]$txt, [int]$col, [int]$row, [int]$w, [int]$h, [int]$bf = 3, [int]$cp = 4, [int]$pp = 0, [int]$colSpan = 1, [int]$hdr = 0)
        $t = ConvertTo-XmlSafe $txt
        return "<hp:tc name=`"`" header=`"$hdr`" hasMargin=`"1`" protect=`"0`" editable=`"0`" dirty=`"0`" borderFillIDRef=`"$bf`"><hp:subList id=`"`" textDirection=`"HORIZONTAL`" lineWrap=`"BREAK`" vertAlign=`"CENTER`" linkListIDRef=`"0`" linkListNextIDRef=`"0`" textWidth=`"0`" textHeight=`"0`" hasTextRef=`"0`" hasNumRef=`"0`"><hp:p id=`"0`" paraPrIDRef=`"$pp`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"$cp`"><hp:t>$t</hp:t></hp:run></hp:p></hp:subList><hp:cellAddr colAddr=`"$col`" rowAddr=`"$row`"/><hp:cellSpan colSpan=`"$colSpan`" rowSpan=`"1`"/><hp:cellSz width=`"$w`" height=`"$h`"/><hp:cellMargin left=`"283`" right=`"283`" top=`"142`" bottom=`"142`"/></hp:tc>"
    }

    $secSb = [Text.StringBuilder]::new()
    [void]$secSb.AppendLine($xmlDecl)
    [void]$secSb.AppendLine('<hs:sec xmlns:ha="http://www.hancom.co.kr/hwpml/2011/app" xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" xmlns:hp10="http://www.hancom.co.kr/hwpml/2016/paragraph" xmlns:hs="http://www.hancom.co.kr/hwpml/2011/section" xmlns:hc="http://www.hancom.co.kr/hwpml/2011/core" xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head" xmlns:hhs="http://www.hancom.co.kr/hwpml/2011/history" xmlns:hm="http://www.hancom.co.kr/hwpml/2011/master-page" xmlns:hpf="http://www.hancom.co.kr/schema/2011/hpf">')

    # First paragraph with A4 secPr + [별첨]
    [void]$secSb.AppendLine('  <hp:p id="0" paraPrIDRef="0" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0">')
    [void]$secSb.AppendLine('    <hp:run charPrIDRef="2">')
    [void]$secSb.AppendLine('      <hp:secPr id="" textDirection="HORIZONTAL" spaceColumns="1134" tabStop="8000" outlineShapeIDRef="1" memoShapeIDRef="0" textVerticalWidthHead="0" masterPageCnt="0">')
    [void]$secSb.AppendLine('        <hp:grid lineGrid="0" charGrid="0" wonggojiFormat="0"/>')
    [void]$secSb.AppendLine('        <hp:startNum pageStartsOn="BOTH" page="0" pic="0" tbl="0" equation="0"/>')
    [void]$secSb.AppendLine('        <hp:visibility hideFirstHeader="0" hideFirstFooter="0" hideFirstMasterPage="0" border="SHOW_ALL" fill="SHOW_ALL" hideFirstPageNum="0" hideFirstEmptyLine="0" showLineNumber="0"/>')
    [void]$secSb.AppendLine('        <hp:pagePr landscape="WIDELY" width="59528" height="84188" gutterType="LEFT_ONLY"><hp:margin header="2834" footer="2834" gutter="0" left="5669" right="5669" top="4252" bottom="4252"/></hp:pagePr>')
    [void]$secSb.AppendLine('      </hp:secPr>')
    [void]$secSb.AppendLine('      <hp:ctrl><hp:colPr id="" type="NEWSPAPER" layout="LEFT" colCount="1" sameSz="1" sameGap="0"/></hp:ctrl>')
    [void]$secSb.AppendLine('      <hp:t>[별첨]</hp:t>')
    [void]$secSb.AppendLine('    </hp:run>')
    [void]$secSb.AppendLine('  </hp:p>')

    # Title with top/bottom solid border
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"3`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"1`"><hp:t>업무 인수인계 전자자료 목록</hp:t></hp:run></hp:p>")
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"1`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"0`"><hp:t>($(ConvertTo-XmlSafe $Title))</hp:t></hp:run></hp:p>")
    [void]$secSb.AppendLine('  <hp:p id="0" paraPrIDRef="4" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0"><hp:run charPrIDRef="2"><hp:t>1. 인수인계 개요</hp:t></hp:run></hp:p>')

    # Table 1: Overview (total width = 48190: 7500 + 16595 + 7500 + 16595)
    $t1Rows = @(
        ('<hp:tr>' + (& $mkCell '소속 부서' 0 0 7500 1800 4 3 1 1 0) + (& $mkCell $Dept 1 0 16595 1800 3 4 0 1 0) + (& $mkCell '작성 일자' 2 0 7500 1800 4 3 1 1 0) + (& $mkCell $TodayKo 3 0 16595 1800 3 4 0 1 0) + '</hp:tr>'),
        ('<hp:tr>' + (& $mkCell '인 계 자' 0 1 7500 1800 4 3 1 1 0) + (& $mkCell $Owner 1 1 16595 1800 3 4 0 1 0) + (& $mkCell '인 수 자' 2 1 7500 1800 4 3 1 1 0) + (& $mkCell $Receiver 3 1 16595 1800 3 4 0 1 0) + '</hp:tr>'),
        ('<hp:tr>' + (& $mkCell '자료 요약' 0 2 7500 1800 4 3 1 1 0) + (& $mkCell $SummaryLine 1 2 40690 1800 3 4 0 3 0) + '</hp:tr>'),
        ('<hp:tr>' + (& $mkCell '원본 경로' 0 3 7500 1800 4 3 1 1 0) + (& $mkCell $SrcFull 1 3 40690 1800 3 4 0 3 0) + '</hp:tr>')
    ) -join "`r`n"
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"0`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"0`"><hp:tbl id=`"1`" zOrder=`"0`" numberingType=`"TABLE`" textWrap=`"TOP_AND_BOTTOM`" textFlow=`"BOTH_SIDES`" lock=`"0`" dropcapstyle=`"None`" pageBreak=`"CELL`" repeatHeader=`"0`" rowCnt=`"4`" colCnt=`"4`" cellSpacing=`"0`" borderFillIDRef=`"3`" noAdjust=`"0`"><hp:sz width=`"48190`" widthRelTo=`"ABSOLUTE`" height=`"7200`" heightRelTo=`"ABSOLUTE`" protect=`"0`"/><hp:pos treatAsChar=`"1`" affectLSpacing=`"0`" flowWithText=`"1`" allowOverlap=`"0`" holdAnchorAndSO=`"0`" vertRelTo=`"PARA`" horzRelTo=`"COLUMN`" vertAlign=`"TOP`" horzAlign=`"LEFT`" vertOffset=`"0`" horzOffset=`"0`"/><hp:outMargin left=`"0`" right=`"0`" top=`"142`" bottom=`"283`"/><hp:inMargin left=`"283`" right=`"283`" top=`"142`" bottom=`"142`"/>$t1Rows</hp:tbl></hp:run></hp:p>")

    [void]$secSb.AppendLine('  <hp:p id="0" paraPrIDRef="4" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0"><hp:run charPrIDRef="2"><hp:t>2. 인계 전자자료 세부 목록</hp:t></hp:run></hp:p>')

    # Table 2: File list (widths sum = 48190: 2600 + 5400 + 9200 + 13990 + 4200 + 5600 + 7200)
    $recArr = @($Records)
    $t2Sb = [Text.StringBuilder]::new()
    [void]$t2Sb.AppendLine('<hp:tr>' +
        (& $mkCell '연번' 0 0 2600 1700 4 3 1 1 1) +
        (& $mkCell '구분' 1 0 5400 1700 4 3 1 1 1) +
        (& $mkCell '폴더' 2 0 9200 1700 4 3 1 1 1) +
        (& $mkCell '파일명' 3 0 13990 1700 4 3 1 1 1) +
        (& $mkCell '크기(MB)' 4 0 4200 1700 4 3 1 1 1) +
        (& $mkCell '수정일' 5 0 5600 1700 4 3 1 1 1) +
        (& $mkCell '비고' 6 0 7200 1700 4 3 1 1 1) + '</hp:tr>')
    $ri = 0
    foreach ($rec in $recArr) {
        $ri++
        $szStr = ('{0:N2}' -f [double]$rec.크기MB)
        $dtShort = ([string]$rec.수정일)
        if ($dtShort.Length -ge 10) { $dtShort = $dtShort.Substring(0, 10) }
        $stShort = switch ([string]$rec.상태) { '구버전분리' { '구버전' } default { [string]$rec.상태 } }
        [void]$t2Sb.AppendLine('<hp:tr>' +
            (& $mkCell ([string]$ri) 0 $ri 2600 1600 3 4 1 1 0) +
            (& $mkCell $stShort 1 $ri 5400 1600 3 4 1 1 0) +
            (& $mkCell ([string]$rec.폴더) 2 $ri 9200 1600 3 4 0 1 0) +
            (& $mkCell ([string]$rec.파일명) 3 $ri 13990 1600 3 4 0 1 0) +
            (& $mkCell $szStr 4 $ri 4200 1600 3 4 2 1 0) +
            (& $mkCell $dtShort 5 $ri 5600 1600 3 4 1 1 0) +
            (& $mkCell ([string]$rec.비고) 6 $ri 7200 1600 3 4 0 1 0) + '</hp:tr>')
    }
    $t2RowCnt = $ri + 1
    $t2H = $t2RowCnt * 1650
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"0`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"0`"><hp:tbl id=`"2`" zOrder=`"0`" numberingType=`"TABLE`" textWrap=`"TOP_AND_BOTTOM`" textFlow=`"BOTH_SIDES`" lock=`"0`" dropcapstyle=`"None`" pageBreak=`"CELL`" repeatHeader=`"1`" rowCnt=`"$t2RowCnt`" colCnt=`"7`" cellSpacing=`"0`" borderFillIDRef=`"3`" noAdjust=`"0`"><hp:sz width=`"48190`" widthRelTo=`"ABSOLUTE`" height=`"$t2H`" heightRelTo=`"ABSOLUTE`" protect=`"0`"/><hp:pos treatAsChar=`"0`" affectLSpacing=`"0`" flowWithText=`"1`" allowOverlap=`"0`" holdAnchorAndSO=`"0`" vertRelTo=`"PARA`" horzRelTo=`"COLUMN`" vertAlign=`"TOP`" horzAlign=`"LEFT`" vertOffset=`"0`" horzOffset=`"0`"/><hp:outMargin left=`"0`" right=`"0`" top=`"142`" bottom=`"700`"/><hp:inMargin left=`"283`" right=`"283`" top=`"142`" bottom=`"142`"/>$($t2Sb.ToString())</hp:tbl></hp:run></hp:p>")

    # Section 3: Sign-off
    [void]$secSb.AppendLine('  <hp:p id="0" paraPrIDRef="4" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0"><hp:run charPrIDRef="2"><hp:t>3. 인계·인수 확인</hp:t></hp:run></hp:p>')
    [void]$secSb.AppendLine('  <hp:p id="0" paraPrIDRef="1" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0"><hp:run charPrIDRef="0"><hp:t>위와 같이 업무 관련 전자자료 일체를 이상 없이 인계·인수하였음을 확인합니다.</hp:t></hp:run></hp:p>')
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"1`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"0`"><hp:t>$TodayKo</hp:t></hp:run></hp:p>")

    # Table 3: Sign-off (widths sum = 48190: 7690 + 13500 + 13500 + 13500)
    $ownerDisp = if ($Dept -and $Owner) { "$Dept / $Owner" } elseif ($Owner) { $Owner } else { $Dept }
    $recvDisp  = if ($Receiver) { $Receiver } else { '' }
    $apprDisp  = if ($Approver) { $Approver } else { '' }
    $t3Rows = @(
        ('<hp:tr>' + (& $mkCell '구분' 0 0 7690 1800 4 3 1 1 0) + (& $mkCell '인 계 자' 1 0 13500 1800 4 3 1 1 0) + (& $mkCell '인 수 자' 2 0 13500 1800 4 3 1 1 0) + (& $mkCell '확 인 자 (부서장)' 3 0 13500 1800 4 3 1 1 0) + '</hp:tr>'),
        ('<hp:tr>' + (& $mkCell '소속 / 성명' 0 1 7690 1900 4 3 1 1 0) + (& $mkCell $ownerDisp 1 1 13500 1900 3 4 1 1 0) + (& $mkCell $recvDisp 2 1 13500 1900 3 4 1 1 0) + (& $mkCell $apprDisp 3 1 13500 1900 3 4 1 1 0) + '</hp:tr>'),
        ('<hp:tr>' + (& $mkCell '서명 또는 인' 0 2 7690 2800 4 3 1 1 0) + (& $mkCell '(인)' 1 2 13500 2800 3 4 2 1 0) + (& $mkCell '(인)' 2 2 13500 2800 3 4 2 1 0) + (& $mkCell '(인)' 3 2 13500 2800 3 4 2 1 0) + '</hp:tr>')
    ) -join "`r`n"
    [void]$secSb.AppendLine("  <hp:p id=`"0`" paraPrIDRef=`"0`" styleIDRef=`"0`" pageBreak=`"0`" columnBreak=`"0`" merged=`"0`"><hp:run charPrIDRef=`"0`"><hp:tbl id=`"3`" zOrder=`"0`" numberingType=`"TABLE`" textWrap=`"TOP_AND_BOTTOM`" textFlow=`"BOTH_SIDES`" lock=`"0`" dropcapstyle=`"None`" pageBreak=`"CELL`" repeatHeader=`"0`" rowCnt=`"3`" colCnt=`"4`" cellSpacing=`"0`" borderFillIDRef=`"3`" noAdjust=`"0`"><hp:sz width=`"48190`" widthRelTo=`"ABSOLUTE`" height=`"6500`" heightRelTo=`"ABSOLUTE`" protect=`"0`"/><hp:pos treatAsChar=`"1`" affectLSpacing=`"0`" flowWithText=`"1`" allowOverlap=`"0`" holdAnchorAndSO=`"0`" vertRelTo=`"PARA`" horzRelTo=`"COLUMN`" vertAlign=`"TOP`" horzAlign=`"LEFT`" vertOffset=`"0`" horzOffset=`"0`"/><hp:outMargin left=`"0`" right=`"0`" top=`"142`" bottom=`"142`"/><hp:inMargin left=`"283`" right=`"283`" top=`"142`" bottom=`"142`"/>$t3Rows</hp:tbl></hp:run></hp:p>")
    [void]$secSb.AppendLine('</hs:sec>')

    if ([IO.File]::Exists($OutPath)) { [IO.File]::Delete($OutPath) }
    $fs = [IO.File]::Open($OutPath, [IO.FileMode]::Create, [IO.FileAccess]::Write)
    try {
        $za = [IO.Compression.ZipArchive]::new($fs, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $utf8NoBom = [Text.UTF8Encoding]::new($false)
            # 1) mimetype MUST be first & uncompressed
            $eMime = $za.CreateEntry('mimetype', [IO.Compression.CompressionLevel]::NoCompression)
            $sw = $eMime.Open(); $b = [Text.Encoding]::ASCII.GetBytes('application/hwp+zip'); $sw.Write($b, 0, $b.Length); $sw.Close()

            $addXml = {
                param([string]$name, [string]$content)
                $en = $za.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
                $st = $en.Open(); $bytes = $utf8NoBom.GetBytes($content); $st.Write($bytes, 0, $bytes.Length); $st.Close()
            }
            & $addXml 'version.xml' $versionXml
            & $addXml 'META-INF/container.xml' $containerXml
            & $addXml 'Contents/content.hpf' $hpfXml
            & $addXml 'Contents/header.xml' $headerXml
            & $addXml 'Contents/section0.xml' ($secSb.ToString())
        } finally { $za.Dispose() }
    } finally { $fs.Dispose() }
}

function New-HandoverPackage(
    [string]$SourceRoot,
    [string]$DestBase,
    [string]$Title = '업무 인수인계 패키지',
    [string]$Owner = '',
    [string]$Dept = '',
    [string]$Receiver = '',
    [string]$Approver = '',
    [bool]$ExcludeDuplicates = $true,
    [bool]$SeparateOldVersions = $true,
    [scriptblock]$OnProgress = $null
) {
    if (-not [IO.Directory]::Exists($SourceRoot)) { throw '원본 업무 폴더를 찾을 수 없습니다.' }
    $srcFull = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\')
    $destFull = [IO.Path]::GetFullPath($DestBase).TrimEnd('\')
    if ($destFull.Equals($srcFull, [StringComparison]::OrdinalIgnoreCase) -or $destFull.StartsWith($srcFull + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw '저장 위치는 원본 업무 폴더 바깥으로 지정해 주세요.'
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $safeTitle = ($Title -replace '[\\/:*?"<>|]', '_').Trim()
    if (-not $safeTitle) { $safeTitle = '업무_인수인계' }
    $packDir = Join-Path $destFull ($safeTitle + '_' + $stamp)
    [void][IO.Directory]::CreateDirectory($packDir)

    $scan = Get-SingleRootScan $srcFull
    $allFiles = @($scan.Files)
    if ($OnProgress) { & $OnProgress ("대상 파일 {0:N0}개 분석 중..." -f $allFiles.Count) }

    # 1) 버전 그룹 판별 (같은 폴더·같은 기본명·같은 확장자 중 최신 1개 외에는 구버전 후보)
    $oldVersionSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($SeparateOldVersions) {
        $vGroups = @{}
        foreach ($f in $allFiles) {
            $vb = Get-VersionBase ([IO.Path]::GetFileNameWithoutExtension($f.Name))
            if (-not $vb) { continue }
            $k = ($f.DirectoryName + '|' + $vb + '|' + $f.Extension).ToLower()
            if (-not $vGroups.ContainsKey($k)) { $vGroups[$k] = [Collections.Generic.List[IO.FileInfo]]::new() }
            $vGroups[$k].Add($f)
        }
        foreach ($k in @($vGroups.Keys)) {
            $g = $vGroups[$k]
            if ($g.Count -lt 2) { continue }
            $sorted = @($g | Sort-Object `
                @{ Expression={ [bool]([regex]::IsMatch([IO.Path]::GetFileNameWithoutExtension($_.Name), '(복사본|\(\d+\)\s*$|사본|copy\s*\d*$)', 'IgnoreCase')) }; Ascending=$true }, `
                @{ Expression='LastWriteTime'; Descending=$true }, `
                @{ Expression={ $_.Name.Length }; Ascending=$true })
            for ($i = 1; $i -lt $sorted.Count; $i++) { [void]$oldVersionSet.Add($sorted[$i].FullName) }
        }
    }

    # 2) 중복 제거 + 복사 + SHA-256 검증
    $seenHashes = @{}
    $records = [Collections.Generic.List[object]]::new()
    $copiedCount = 0; $dupSkipped = 0; $oldMoved = 0; $failCount = 0; $totalBytes = 0L

    # 원본(사본/복사본 이름 아님) -> 구버전 아님 -> 짧은 파일명 -> 최신 수정일 우선으로 유지
    $ordered = @($allFiles | Sort-Object `
        @{ Expression={ $oldVersionSet.Contains($_.FullName) } }, `
        @{ Expression={ [bool]([regex]::IsMatch([IO.Path]::GetFileNameWithoutExtension($_.Name), '(복사본|\(\d+\)\s*$|사본|copy\s*\d*$)', 'IgnoreCase')) } }, `
        @{ Expression={ $_.Name.Length } }, `
        @{ Expression='LastWriteTime'; Descending=$true })
    $totalCount = $ordered.Count
    $idx = 0
    foreach ($f in $ordered) {
        $idx++
        if ($OnProgress) { & $OnProgress ("검증 복사 중 ({0:N0}/{1:N0}): {2}" -f $idx, $totalCount, $f.Name) }
        if ($script:Cancel) { throw [OperationCanceledException]::new('사용자가 패키지 생성을 중단했습니다.') }
        $rel = $f.FullName.Substring($srcFull.Length).TrimStart('\')
        $folderRel = [IO.Path]::GetDirectoryName($rel)
        if (-not $folderRel) { $folderRel = '(루트)' }
        try {
            $hash = Get-SafeDigest $f.FullName
            if ($script:Cancel) { throw [OperationCanceledException]::new('사용자가 패키지 생성을 중단했습니다.') }
            if ($ExcludeDuplicates -and $seenHashes.ContainsKey($hash)) {
                $dupSkipped++
                $records.Add([pscustomobject]@{
                    상태='중복제외'; 분류='중복사본'; 폴더=$folderRel; 파일명=$f.Name; 크기MB=[math]::Round($f.Length/1MB,2);
                    수정일=$f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); 상대경로=''; 비고=('동일 파일 유지: ' + $seenHashes[$hash]); SHA256=$hash
                })
                continue
            }
            if (-not $seenHashes.ContainsKey($hash)) { $seenHashes[$hash] = $rel }

            $isOldVer = $SeparateOldVersions -and $oldVersionSet.Contains($f.FullName)
            $targetRel = if ($isOldVer) { Join-Path '99_구버전_참고' $rel } else { $rel }
            $targetFull = Join-Path $packDir $targetRel
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($targetFull))
            [IO.File]::Copy($f.FullName, $targetFull, $false)
            $verifyHash = Get-SafeDigest $targetFull
            if ($verifyHash -ne $hash) { throw '복사 후 SHA-256 무결성 불일치' }

            $copiedCount++
            if ($isOldVer) { $oldMoved++ }
            $totalBytes += $f.Length
            $stVal = if ($isOldVer) { '구버전분리' } else { '포함' }
            $catVal = if ($isOldVer) { '구버전 참고' } else { '핵심 업무자료' }
            $noteVal = if ($isOldVer) { '구버전 분리 보관' } else { '최신본 확인' }
            $records.Add([pscustomobject]@{
                상태=$stVal; 분류=$catVal;
                폴더=$folderRel; 파일명=$f.Name; 크기MB=[math]::Round($f.Length/1MB,2);
                수정일=$f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); 상대경로=$targetRel; 비고=$noteVal; SHA256=$hash
            })
        } catch [OperationCanceledException] {
            throw
        } catch {
            $failCount++
            $records.Add([pscustomobject]@{
                상태='실패'; 분류='오류'; 폴더=$folderRel; 파일명=$f.Name; 크기MB=[math]::Round($f.Length/1MB,2);
                수정일=$f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); 상대경로=''; 비고=$_.Exception.Message; SHA256=''
            })
        }
    }

    # 3) CSV 목차 저장 (UTF-8 BOM)
    $csvPath = Join-Path $packDir '00_인수인계_목록.csv'
    $csvLines = @($records | ConvertTo-Csv -NoTypeInformation)
    [IO.File]::WriteAllText($csvPath, ($csvLines -join "`r`n"), [Text.UTF8Encoding]::new($true))

    # 4) 공공기관 공문서 별첨 양식 HTML 생성 (A4 인쇄/PDF 저장 최적화 + 오프라인 검색)
    $htmlRows = [Text.StringBuilder]::new()
    $rowNo = 0
    foreach ($r in $records) {
        $rowNo++
        $stCls = switch ($r.상태) {
            '포함' { 'st-ok' }
            '구버전분리' { 'st-old' }
            '중복제외' { 'st-dup' }
            default { 'st-err' }
        }
        $fileCell = if ($r.상대경로) {
            $href = ($r.상대경로 -replace '\\','/')
            '<a href="' + [Uri]::EscapeUriString($href) + '" target="_blank">' + (ConvertTo-HtmlSafe $r.파일명) + '</a>'
        } else { ConvertTo-HtmlSafe $r.파일명 }
        [void]$htmlRows.AppendLine(
            ('<tr data-st="{0}"><td class="c">{1}</td><td class="c"><span class="st {2}">{0}</span></td><td class="path">{3}</td><td class="fn">{4}</td><td class="r">{5:N2}</td><td class="c">{6}</td><td>{7}</td></tr>' -f
                (ConvertTo-HtmlSafe $r.상태), $rowNo, $stCls, (ConvertTo-HtmlSafe $r.폴더), $fileCell, $r.크기MB, (ConvertTo-HtmlSafe $r.수정일), (ConvertTo-HtmlSafe $r.비고))
        )
    }

    $todayKo = Get-Date -Format 'yyyy년 MM월 dd일'
    $htmlDoc = @"
<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<title>[별첨] $(ConvertTo-HtmlSafe $Title)</title>
<style>
@page { size: A4 portrait; margin: 16mm 14mm; }
* { box-sizing: border-box; }
body {
  font-family: 'Malgun Gothic', '맑은 고딕', 'Batang', sans-serif;
  margin: 0; padding: 24px 0 40px;
  background: #e5e7eb; color: #111111;
  font-size: 12px; line-height: 1.5;
  word-break: keep-all; overflow-wrap: break-word;
}
.sheet {
  width: 210mm; min-height: 297mm; margin: 0 auto;
  background: #ffffff; padding: 18mm 16mm;
  box-shadow: 0 4px 20px rgba(0,0,0,0.12);
}
.toolbar {
  width: 210mm; margin: 0 auto 12px;
  display: flex; align-items: center; justify-content: space-between; gap: 8px;
  background: #ffffff; border: 1px solid #cbd5e1; padding: 10px 14px;
}
.toolbar-l { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
.toolbar input, .toolbar select {
  padding: 6px 10px; border: 1px solid #94a3b8; font-size: 12px; font-family: inherit;
}
.toolbar input { width: 220px; }
.btn-print {
  padding: 7px 14px; background: #1e3a5f; color: #ffffff;
  border: 0; font-size: 12px; font-weight: 700; cursor: pointer; font-family: inherit;
}
.btn-print:hover { background: #152b47; }

.annex-tag { font-size: 12px; font-weight: 700; color: #111111; margin-bottom: 6px; }
.doc-title {
  text-align: center; font-size: 20px; font-weight: 700; letter-spacing: 0.08em;
  padding: 10px 0 12px; margin: 0 0 18px;
  border-top: 2px solid #111111; border-bottom: 2px solid #111111;
}
.doc-sub { display: block; font-size: 12px; font-weight: 500; letter-spacing: 0; color: #374151; margin-top: 4px; }
.sec-h { font-size: 13px; font-weight: 700; margin: 18px 0 7px; color: #111111; }

table.gov { width: 100%; border-collapse: collapse; table-layout: fixed; font-size: 11.5px; }
table.gov th, table.gov td {
  border: 1px solid #333333; padding: 6px 8px; vertical-align: middle;
}
table.gov th {
  background: #f1f3f5; font-weight: 700; text-align: center; color: #111111;
}
table.gov td.c { text-align: center; }
table.gov td.r { text-align: right; font-variant-numeric: tabular-nums; }
table.gov td.path { font-size: 10.5px; color: #374151; overflow-wrap: anywhere; }
table.gov td.fn { font-weight: 600; overflow-wrap: anywhere; }
table.gov thead { display: table-header-group; }
table.gov tr { page-break-inside: avoid; }
a { color: #111111; text-decoration: none; }
a:hover { text-decoration: underline; color: #1e3a5f; }

.st { font-size: 10.5px; font-weight: 700; }
.st-ok { color: #111111; }
.st-old { color: #6b4e16; }
.st-dup { color: #52525b; }
.st-err { color: #991b1b; }

.confirm-box { margin-top: 22px; page-break-inside: avoid; }
.confirm-txt { text-align: center; font-size: 12.5px; font-weight: 600; margin: 12px 0 8px; }
.confirm-date { text-align: center; font-size: 12px; margin-bottom: 14px; }
.sign-cell { height: 42px; text-align: right; padding-right: 12px !important; color: #4b5563; }
.foot-note { margin-top: 12px; font-size: 10px; color: #6b7280; display: flex; justify-content: space-between; }

@media print {
  body { background: #ffffff; padding: 0; }
  .toolbar { display: none !important; }
  .sheet { width: auto; min-height: auto; margin: 0; padding: 0; box-shadow: none; }
  a { color: #111111 !important; text-decoration: none !important; }
}
</style>
</head>
<body>
<div class="toolbar">
  <div class="toolbar-l">
    <input id="q" placeholder="파일명, 폴더명, 비고 검색..." oninput="flt()">
    <select id="st" onchange="flt()">
      <option value="">전체 구분</option>
      <option value="포함">포함 (핵심 업무자료)</option>
      <option value="구버전분리">구버전 분리</option>
      <option value="중복제외">중복 제외</option>
      <option value="실패">실패</option>
    </select>
    <span id="cntLbl" style="font-size:11.5px;color:#475569;font-weight:600;">총 $($records.Count)건</span>
  </div>
  <button class="btn-print" onclick="window.print()">A4 인쇄 / PDF 저장</button>
</div>

<div class="sheet">
  <div class="annex-tag">[별첨]</div>
  <h1 class="doc-title">
    업무 인수인계 전자자료 목록
    <span class="doc-sub">($(ConvertTo-HtmlSafe $Title))</span>
  </h1>

  <div class="sec-h">1. 인수인계 개요</div>
  <table class="gov">
    <colgroup><col style="width:15%"><col style="width:35%"><col style="width:15%"><col style="width:35%"></colgroup>
    <tr>
      <th>소속 부서</th><td contenteditable="true">$(ConvertTo-HtmlSafe $Dept)</td>
      <th>작성 일자</th><td contenteditable="true">$todayKo</td>
    </tr>
    <tr>
      <th>인 계 자</th><td contenteditable="true">$(ConvertTo-HtmlSafe $Owner)</td>
      <th>인 수 자</th><td contenteditable="true">$(if ($Receiver) { ConvertTo-HtmlSafe $Receiver } else { '&nbsp;' })</td>
    </tr>
    <tr>
      <th>자료 요약</th>
      <td colspan="3">포함 <strong>$copiedCount건</strong> ($([math]::Round($totalBytes/1MB,2)) MB) / 구버전 분리 $oldMoved건 / 중복 제외 $dupSkipped건 / 임시파일 제외 $($scan.Junk.Count)건</td>
    </tr>
    <tr>
      <th>원본 경로</th>
      <td colspan="3" class="path">$(ConvertTo-HtmlSafe $srcFull)</td>
    </tr>
  </table>

  <div class="sec-h">2. 인계 전자자료 세부 목록</div>
  <table class="gov">
    <colgroup>
      <col style="width:6%"><col style="width:10%"><col style="width:20%">
      <col style="width:28%"><col style="width:9%"><col style="width:12%"><col style="width:15%">
    </colgroup>
    <thead>
      <tr><th>연번</th><th>구분</th><th>폴더</th><th>파일명</th><th>크기(MB)</th><th>수정일</th><th>비고</th></tr>
    </thead>
    <tbody id="tb">
$($htmlRows.ToString())
    </tbody>
  </table>

  <div class="confirm-box">
    <div class="sec-h">3. 인계·인수 확인</div>
    <div class="confirm-txt">위와 같이 업무 관련 전자자료 일체를 이상 없이 인계·인수하였음을 확인합니다.</div>
    <div class="confirm-date" contenteditable="true">$todayKo</div>
    <table class="gov">
      <colgroup><col style="width:16%"><col style="width:28%"><col style="width:28%"><col style="width:28%"></colgroup>
      <tr><th>구분</th><th>인 계 자</th><th>인 수 자</th><th>확 인 자 (부서장)</th></tr>
      <tr><th>소속 / 성명</th><td class="c" contenteditable="true">$(ConvertTo-HtmlSafe $Dept) / $(ConvertTo-HtmlSafe $Owner)</td><td class="c" contenteditable="true">$(if ($Receiver) { ConvertTo-HtmlSafe $Receiver } else { '&nbsp;' })</td><td class="c" contenteditable="true">$(if ($Approver) { ConvertTo-HtmlSafe $Approver } else { '&nbsp;' })</td></tr>
      <tr><th>서명 또는 인</th><td class="sign-cell">(인)</td><td class="sign-cell">(인)</td><td class="sign-cell">(인)</td></tr>
    </table>
  </div>

  <div class="foot-note">
    <span>※ 본 문서는 인수인계서 본문의 별첨 자료로 출력하거나 PDF로 저장할 수 있습니다. (개요·서명란은 클릭해 직접 수정 가능)</span>
    <span>생성일시: $(Get-Date -Format 'yyyy-MM-dd HH:mm')</span>
  </div>
</div>

<script>
function flt(){
  var q=document.getElementById('q').value.toLowerCase();
  var st=document.getElementById('st').value;
  var rows=document.getElementById('tb').rows;
  var vis=0;
  for(var i=0;i<rows.length;i++){
    var r=rows[i];
    var ok=(!st || r.getAttribute('data-st')===st) && (!q || r.innerText.toLowerCase().indexOf(q)>=0);
    r.style.display=ok?'':'none';
    if(ok) vis++;
  }
  document.getElementById('cntLbl').textContent='표시 '+vis+'건 / 총 '+rows.length+'건';
}
</script>
</body>
</html>
"@
    $htmlPath = Join-Path $packDir '00_별첨_업무인수인계_자료목록.html'
    [IO.File]::WriteAllText($htmlPath, $htmlDoc, [Text.UTF8Encoding]::new($true))

    # 4-2) 한글(.hwpx) 별첨 문서 자동 생성 (OWPML 표준)
    $hwpxPath = Join-Path $packDir '00_별첨_업무인수인계_자료목록.hwpx'
    $sumLine = "포함 $($copiedCount)건 ($([math]::Round($totalBytes/1MB,2)) MB) / 구버전 분리 $($oldMoved)건 / 중복 제외 $($dupSkipped)건 / 임시파일 제외 $($scan.Junk.Count)건"
    try {
        Export-HandoverHwpx -OutPath $hwpxPath -Title $Title -Dept $Dept -Owner $Owner -Receiver $Receiver -Approver $Approver -SrcFull $srcFull -TodayKo $todayKo -SummaryLine $sumLine -Records $records
    } catch {
        $hwpxPath = ''
    }

    # 5) 요약 텍스트 저장
    $summaryTxt = @"
[별첨] $Title
생성일시: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
소속 부서: $Dept
인계자: $Owner / 인수자: $Receiver / 확인자: $Approver
원본 폴더: $srcFull
패키지 위치: $packDir

- 포함 파일: $copiedCount 개 ($([math]::Round($totalBytes/1MB,2)) MB, 원본 동일성 확인 완료)
- 구버전 분리(99_구버전_참고): $oldMoved 개
- 중복 제외: $dupSkipped 개
- 임시파일 제외: $($scan.Junk.Count) 개
- 실패: $failCount 개

안내:
1) 00_별첨_업무인수인계_자료목록.hwpx 는 한글(HWP)에서 바로 열어 편집·인쇄할 수 있는 별첨 양식입니다.
2) 00_별첨_업무인수인계_자료목록.html 은 브라우저로 열어 A4 인쇄/PDF 저장 및 오프라인 검색이 가능합니다.
3) 00_인수인계_목록.csv 는 엑셀 첨부·결재 증빙용입니다.
"@
    [IO.File]::WriteAllText((Join-Path $packDir '00_인수인계_요약.txt'), $summaryTxt, [Text.UTF8Encoding]::new($true))

    return [pscustomobject]@{
        PackageDir=$packDir; HtmlPath=$htmlPath; HwpxPath=$hwpxPath; CsvPath=$csvPath;
        Copied=$copiedCount; OldSeparated=$oldMoved; DupSkipped=$dupSkipped; JunkSkipped=$scan.Junk.Count; Failed=$failCount; TotalBytes=$totalBytes
    }
}

function Show-HandoverPackDialog {
    if (-not (Assert-LicensedAction '인수인계 패키지 생성')) { return }
    $dlg = [Windows.Forms.Form]::new()
    $dlg.Text = '인수인계 패키지 생성'; $dlg.Size = '680,430'; $dlg.StartPosition = 'CenterParent'; $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false
    $dlg.Font = [Drawing.Font]::new('Malgun Gothic', 9)

    $lblDesc = [Windows.Forms.Label]::new(); $lblDesc.Location = '16,14'; $lblDesc.Size = '635,44'
    $lblDesc.Text = "선택한 업무 폴더에서 임시파일과 중복 사본을 자동으로 걸러내고, 구버전은 별도 폴더로 분리한 뒤`n오프라인 검색용 목차(HTML)와 엑셀 목록(CSV)이 포함된 인수인계 패키지를 생성합니다. 원본은 변경하지 않습니다."

    $lSrc = [Windows.Forms.Label]::new(); $lSrc.Text = '원본 업무 폴더'; $lSrc.Location = '16,72'; $lSrc.Size = '105,22'
    $tSrc = [Windows.Forms.TextBox]::new(); $tSrc.Location = '126,69'; $tSrc.Size = '430,24'; $tSrc.Text = $txtRoot.Text
    $bSrc = [Windows.Forms.Button]::new(); $bSrc.Text = '폴더 선택'; $bSrc.Location = '564,67'; $bSrc.Size = '85,27'

    $lDst = [Windows.Forms.Label]::new(); $lDst.Text = '패키지 저장 위치'; $lDst.Location = '16,108'; $lDst.Size = '105,22'
    $tDst = [Windows.Forms.TextBox]::new(); $tDst.Location = '126,105'; $tDst.Size = '430,24'
    if ([IO.Directory]::Exists('D:\')) { $tDst.Text = 'D:\인수인계_패키지' } else { $tDst.Text = [Environment]::GetFolderPath('DesktopDirectory') }
    $bDst = [Windows.Forms.Button]::new(); $bDst.Text = '위치 선택'; $bDst.Location = '564,103'; $bDst.Size = '85,27'

    $lTit = [Windows.Forms.Label]::new(); $lTit.Text = '패키지 제목'; $lTit.Location = '16,144'; $lTit.Size = '105,22'
    $tTit = [Windows.Forms.TextBox]::new(); $tTit.Location = '126,141'; $tTit.Size = '523,24'; $tTit.Text = '업무_인수인계_패키지'

    $lOwn = [Windows.Forms.Label]::new(); $lOwn.Text = '인계자 / 부서'; $lOwn.Location = '16,180'; $lOwn.Size = '105,22'
    $tOwn = [Windows.Forms.TextBox]::new(); $tOwn.Location = '126,177'; $tOwn.Size = '240,24'; $tOwn.Text = $env:USERNAME
    $tDep = [Windows.Forms.TextBox]::new(); $tDep.Location = '376,177'; $tDep.Size = '273,24'; $tDep.Text = '소속 부서'

    $chkDup = [Windows.Forms.CheckBox]::new(); $chkDup.Text = 'SHA-256 완전 중복 파일 자동 제외 (1부만 포함)'; $chkDup.Location = '126,216'; $chkDup.AutoSize = $true; $chkDup.Checked = $true
    $chkVer = [Windows.Forms.CheckBox]::new(); $chkVer.Text = '최종·수정본 중 예전 버전은 99_구버전_참고 폴더로 분리'; $chkVer.Location = '126,242'; $chkVer.AutoSize = $true; $chkVer.Checked = $true

    $lblSt = [Windows.Forms.Label]::new(); $lblSt.Location = '16,280'; $lblSt.Size = '635,44'; $lblSt.ForeColor = [Drawing.Color]::FromArgb(30, 64, 175); $lblSt.Text = '준비됨. [패키지 생성]을 누르면 검증 복사와 목차 생성을 시작합니다.'

    $bRun = [Windows.Forms.Button]::new(); $bRun.Text = '패키지 생성'; $bRun.Location = '245,340'; $bRun.Size = '130,34'; $bRun.FlatStyle = 'Flat'; $bRun.BackColor = [Drawing.Color]::FromArgb(37, 99, 235); $bRun.ForeColor = [Drawing.Color]::White; $bRun.Font = [Drawing.Font]::new('Malgun Gothic', 9, [Drawing.FontStyle]::Bold)
    $bCancel = [Windows.Forms.Button]::new(); $bCancel.Text = '작업 중단'; $bCancel.Location = '385,340'; $bCancel.Size = '120,34'; $bCancel.FlatStyle = 'Flat'; $bCancel.BackColor = [Drawing.Color]::FromArgb(254, 226, 226); $bCancel.ForeColor = [Drawing.Color]::FromArgb(185, 28, 28); $bCancel.Enabled = $false
    $bCls = [Windows.Forms.Button]::new(); $bCls.Text = '닫기'; $bCls.Location = '515,340'; $bCls.Size = '130,34'; $bCls.FlatStyle = 'Flat'; $bCls.BackColor = [Drawing.Color]::FromArgb(241, 245, 249)

    $packState = @{ Running = $false }
    $bSrc.Add_Click({ $p=[Windows.Forms.FolderBrowserDialog]::new(); if($p.ShowDialog($dlg)-eq'OK'){$tSrc.Text=$p.SelectedPath}; $p.Dispose() })
    $bDst.Add_Click({ $p=[Windows.Forms.FolderBrowserDialog]::new(); if($p.ShowDialog($dlg)-eq'OK'){$tDst.Text=$p.SelectedPath}; $p.Dispose() })
    $bCancel.Add_Click({
        $script:Cancel = $true
        $bCancel.Enabled = $false
        $lblSt.Text = '작업을 중단하는 중입니다... (현재 파일 처리 후 즉시 멈춥니다)'
        [Windows.Forms.Application]::DoEvents()
    })
    $bCls.Add_Click({
        if ($packState.Running) { $script:Cancel = $true; $lblSt.Text = '작업을 중단하는 중입니다...' }
        else { $dlg.Close() }
    })
    $dlg.Add_FormClosing({
        param($s, $e)
        if ($packState.Running) {
            $script:Cancel = $true
            $e.Cancel = $true
            $lblSt.Text = '작업을 중단하는 중입니다. 중단이 끝난 뒤 닫아 주세요.'
        }
    })
    $bRun.Add_Click({
        if (-not $tSrc.Text.Trim() -or -not $tDst.Text.Trim()) { Show-Msg '원본 업무 폴더와 저장 위치를 모두 입력해 주세요.'; return }
        $packState.Running = $true
        $script:Cancel = $false
        $bRun.Enabled = $false; $bCls.Enabled = $false; $bCancel.Enabled = $true
        try {
            $res = New-HandoverPackage -SourceRoot $tSrc.Text.Trim() -DestBase $tDst.Text.Trim() -Title $tTit.Text.Trim() -Owner $tOwn.Text.Trim() -Dept $tDep.Text.Trim() -ExcludeDuplicates $chkDup.Checked -SeparateOldVersions $chkVer.Checked -OnProgress {
                param($msg); $lblSt.Text = $msg; [Windows.Forms.Application]::DoEvents()
            }
            $lblSt.Text = ('생성 완료 - 포함 {0}개 / 구버전분리 {1}개 / 중복제외 {2}개 / 실패 {3}개' -f $res.Copied, $res.OldSeparated, $res.DupSkipped, $res.Failed)
            Show-Msg ("인수인계 패키지를 만들었습니다.`n`n위치: {0}`n포함 파일: {1}개 ({2:N2} MB)`n구버전 분리: {3}개 / 중복 제외: {4}개 / 임시 제외: {5}개" -f $res.PackageDir, $res.Copied, ($res.TotalBytes/1MB), $res.OldSeparated, $res.DupSkipped, $res.JunkSkipped)
            Open-InExplorer $res.PackageDir
        } catch [OperationCanceledException] {
            $lblSt.Text = '인수인계 패키지 생성을 중단했습니다.'
            Show-Msg '인수인계 패키지 생성을 중단했습니다.'
        } catch {
            $lblSt.Text = '오류: ' + $_.Exception.Message
            Show-Msg ('패키지 생성 오류: ' + $_.Exception.Message) 'Error'
        } finally {
            $packState.Running = $false
            $script:Cancel = $false
            $bRun.Enabled = $true; $bCls.Enabled = $true; $bCancel.Enabled = $false
        }
    })

    $dlg.Controls.AddRange(@($lblDesc,$lSrc,$tSrc,$bSrc,$lDst,$tDst,$bDst,$lTit,$tTit,$lOwn,$tOwn,$tDep,$chkDup,$chkVer,$lblSt,$bRun,$bCancel,$bCls))
    [void](Show-ModalDialog $dlg)
    $dlg.Dispose()
}

function Normalize-DiffText([string]$text) {
    if (-not $text) { return '' }
    $norm = $text -replace "`r`n", "`n" -replace "`r", "`n"
    $lines = $norm.Split("`n")
    $out = [Collections.Generic.List[string]]::new()
    foreach ($ln in $lines) {
        $t = $ln.Trim()
        if ($t.Length -gt 160) {
            # 줄바꿈이 없는 긴 문단은 문장 경계에서 보기 좋게 분리
            $parts = [regex]::Split($t, '(?<=[.!?])\s+(?=[^\s])')
            foreach ($p in $parts) {
                $pt = $p.Trim()
                if ($pt) { $out.Add($pt) }
            }
        } elseif ($t.Length -gt 0) {
            $out.Add($t)
        }
    }
    return ($out -join "`n")
}

function Compare-DocumentTexts([string]$LeftPath, [string]$RightPath) {
    if (-not ('OfflineTextDiff' -as [type])) { Add-Type -TypeDefinition $script:NativeTextSource -ErrorAction Stop }
    $fiL = Get-Item -LiteralPath $LeftPath -ErrorAction Stop
    $fiR = Get-Item -LiteralPath $RightPath -ErrorAction Stop
    $txtL = ''; $txtR = ''
    try { $txtL = Normalize-DiffText (Read-DocumentText $fiL) } catch { $txtL = '' }
    try { $txtR = Normalize-DiffText (Read-DocumentText $fiR) } catch { $txtR = '' }
    $diff = [OfflineTextDiff]::Compute($txtL, $txtR)
    # 텍스트 추출 결과가 동일하거나 비어 있더라도 실제 파일 용량/SHA-256이 다르면 거짓 '동일'을 절대 표시하지 않음!
    if ($diff.Added -eq 0 -and $diff.Removed -eq 0) {
        $hL = Get-SafeDigest $fiL.FullName
        $hR = Get-SafeDigest $fiR.FullName
        if ($hL -ne $hR -or $fiL.Length -ne $fiR.Length) {
            $metaL = if ($fiL.Extension -ieq '.pdf') { $m = Get-PdfQuickMeta $fiL.FullName; " | 페이지 $($m.Pages)쪽 / 스트림 $($m.Streams)개" } else { '' }
            $metaR = if ($fiR.Extension -ieq '.pdf') { $m = Get-PdfQuickMeta $fiR.FullName; " | 페이지 $($m.Pages)쪽 / 스트림 $($m.Streams)개" } else { '' }
            $synthL = "[바이너리/이미지/서식 변경 감지 - 텍스트 본문 미추출 또는 텍스트 동일]`n이전 파일(A): $($fiL.Name)`n용량: $([math]::Round($fiL.Length/1KB,1)) KB ($($fiL.Length) bytes)$metaL`n수정일: $($fiL.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))`nSHA-256: $($hL.Substring(0,16))..."
            $synthR = "[바이너리/이미지/서식 변경 감지 - 텍스트 본문 미추출 또는 텍스트 동일]`n최신 파일(B): $($fiR.Name)`n용량: $([math]::Round($fiR.Length/1KB,1)) KB ($($fiR.Length) bytes)$metaR`n수정일: $($fiR.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))`nSHA-256: $($hR.Substring(0,16))..."
            $diff = [OfflineTextDiff]::Compute($synthL, $synthR)
        }
    }
    return [pscustomobject]@{
        Left=$fiL; Right=$fiR; LeftChars=$txtL.Length; RightChars=$txtR.Length;
        Added=$diff.Added; Removed=$diff.Removed; Equal=$diff.Equal; Similarity=$diff.SimilarityPercent; Lines=$diff.Lines
    }
}

function Build-GitHubDiffHtml($Result, [bool]$SplitMode = $true, [bool]$OnlyChanged = $false) {
    $lines = @($Result.Lines)
    $n = $lines.Count
    # GitHub 스타일 ±3줄 문맥 마스크 계산
    $show = New-Object bool[] $n
    if (-not $OnlyChanged) {
        for ($i = 0; $i -lt $n; $i++) { $show[$i] = $true }
    } else {
        for ($i = 0; $i -lt $n; $i++) {
            if ($lines[$i].Kind -ne '=') {
                $from = [math]::Max(0, $i - 3)
                $to   = [math]::Min($n - 1, $i + 3)
                for ($j = $from; $j -le $to; $j++) { $show[$j] = $true }
            }
        }
    }

    $sb = [Text.StringBuilder]::new()
    if (-not $SplitMode) {
        # Unified GitHub Diff
        $skipped = 0
        for ($i = 0; $i -lt $n; $i++) {
            if (-not $show[$i]) { $skipped++; continue }
            if ($skipped -gt 0) {
                [void]$sb.AppendLine(('<tr class="hunk"><td colspan="4">@@ 동일한 {0}줄 생략 @@</td></tr>' -f $skipped))
                $skipped = 0
            }
            $ln = $lines[$i]
            $cls = if ($ln.Kind -eq '+') { 'add' } elseif ($ln.Kind -eq '-') { 'del' } else { 'eq' }
            $lno = if ($ln.LeftNo -gt 0) { $ln.LeftNo } else { '' }
            $rno = if ($ln.RightNo -gt 0) { $ln.RightNo } else { '' }
            $mk  = if ($ln.Kind -eq '=') { ' ' } else { $ln.Kind }
            [void]$sb.AppendLine(('<tr class="{0}"><td class="num">{1}</td><td class="num">{2}</td><td class="mk">{3}</td><td class="code">{4}</td></tr>' -f $cls, $lno, $rno, $mk, (ConvertTo-HtmlSafe $ln.Text)))
        }
        if ($skipped -gt 0) { [void]$sb.AppendLine(('<tr class="hunk"><td colspan="4">@@ 동일한 {0}줄 생략 @@</td></tr>' -f $skipped)) }
        $tableHtml = '<table class="diff unified"><colgroup><col class="cnum"><col class="cnum"><col class="cmk"><col></colgroup>' + $sb.ToString() + '</table>'
    } else {
        # Side-by-Side Split GitHub Diff
        $i = 0; $skipped = 0
        while ($i -lt $n) {
            if (-not $show[$i]) { $skipped++; $i++; continue }
            if ($skipped -gt 0) {
                [void]$sb.AppendLine(('<tr class="hunk"><td colspan="6">@@ 동일한 {0}줄 생략 @@</td></tr>' -f $skipped))
                $skipped = 0
            }
            if ($lines[$i].Kind -eq '=') {
                $ln = $lines[$i]
                $txt = ConvertTo-HtmlSafe $ln.Text
                [void]$sb.AppendLine(('<tr class="eq"><td class="num">{0}</td><td class="mk"> </td><td class="code">{1}</td><td class="num sep">{2}</td><td class="mk"> </td><td class="code">{1}</td></tr>' -f $ln.LeftNo, $txt, $ln.RightNo))
                $i++
            } else {
                # 연속된 - 블록과 + 블록을 좌우로 짝맞춤
                $dels = [Collections.Generic.List[object]]::new()
                $adds = [Collections.Generic.List[object]]::new()
                while ($i -lt $n -and $lines[$i].Kind -eq '-') { $dels.Add($lines[$i]); $i++ }
                while ($i -lt $n -and $lines[$i].Kind -eq '+') { $adds.Add($lines[$i]); $i++ }
                $rows = [math]::Max($dels.Count, $adds.Count)
                for ($r = 0; $r -lt $rows; $r++) {
                    if ($r -lt $dels.Count) {
                        $d = $dels[$r]
                        $leftCells = '<td class="num del-g">' + $d.LeftNo + '</td><td class="mk del-c">-</td><td class="code del-c">' + (ConvertTo-HtmlSafe $d.Text) + '</td>'
                    } else {
                        $leftCells = '<td class="num emp"></td><td class="mk emp"></td><td class="code emp"></td>'
                    }
                    if ($r -lt $adds.Count) {
                        $a = $adds[$r]
                        $rightCells = '<td class="num sep add-g">' + $a.RightNo + '</td><td class="mk add-c">+</td><td class="code add-c">' + (ConvertTo-HtmlSafe $a.Text) + '</td>'
                    } else {
                        $rightCells = '<td class="num sep emp"></td><td class="mk emp"></td><td class="code emp"></td>'
                    }
                    [void]$sb.AppendLine('<tr>' + $leftCells + $rightCells + '</tr>')
                }
            }
        }
        if ($skipped -gt 0) { [void]$sb.AppendLine(('<tr class="hunk"><td colspan="6">@@ 동일한 {0}줄 생략 @@</td></tr>' -f $skipped)) }
        $tableHtml = '<table class="diff split"><colgroup><col class="cnum"><col class="cmk"><col class="half"><col class="cnum"><col class="cmk"><col class="half"></colgroup>' + $sb.ToString() + '</table>'
    }

    $emptyNotice = if ($Result.Added -eq 0 -and $Result.Removed -eq 0) { '<div class="empty">두 문서의 내용이 완전히 동일합니다.</div>' } else { '' }
    return @"
<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta http-equiv="X-UA-Compatible" content="IE=edge">
<title>문서 변경점 비교</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:14px 16px 24px;background:#ffffff;color:#1f2328;font-family:'Malgun Gothic',-apple-system,Segoe UI,sans-serif;font-size:13px}
.hdr{background:#f6f8fa;border:1px solid #d0d7de;border-radius:6px 6px 0 0;padding:10px 14px;display:table;width:100%}
.hdr-left{display:table-cell;vertical-align:middle;font-size:12.5px;color:#1f2328}
.hdr-right{display:table-cell;text-align:right;vertical-align:middle;white-space:nowrap}
.fname{font-weight:700;color:#1f2328}
.arrow{color:#6e7781;margin:0 6px}
.stat-add{display:inline-block;background:#dafbe1;color:#116329;font-weight:700;padding:2px 8px;border-radius:12px;font-size:12px;margin-left:6px}
.stat-del{display:inline-block;background:#ffebe9;color:#cf222e;font-weight:700;padding:2px 8px;border-radius:12px;font-size:12px;margin-left:4px}
.stat-sim{display:inline-block;background:#eaeef2;color:#24292f;font-weight:600;padding:2px 8px;border-radius:12px;font-size:12px;margin-left:4px}
table.diff{width:100%;border-collapse:collapse;border:1px solid #d0d7de;border-top:0;table-layout:fixed;font-size:12.5px;line-height:1.58}
col.cnum{width:44px}col.cmk{width:22px}col.half{width:50%}
td{padding:2px 8px;vertical-align:top;word-wrap:break-word;overflow-wrap:break-word;white-space:pre-wrap}
td.num{text-align:right;color:#6e7781;font-family:Consolas,monospace;font-size:11.5px;background:#ffffff;border-right:1px solid #eaeef2;user-select:none;padding:2px 6px}
td.sep{border-left:1px solid #d0d7de}
td.mk{text-align:center;font-family:Consolas,monospace;font-weight:700;user-select:none;padding:2px 2px}
tr.add td.num{background:#ccffd8;color:#116329}
tr.add td.mk,tr.add td.code,.add-c{background:#e6ffec;color:#1f2328}
.add-g{background:#ccffd8 !important;color:#116329 !important}
tr.del td.num{background:#ffd7d5;color:#cf222e}
tr.del td.mk,tr.del td.code,.del-c{background:#ffebe9;color:#1f2328}
.del-g{background:#ffd7d5 !important;color:#cf222e !important}
.emp{background:#f6f8fa !important}
tr.hunk td{background:#ddf4ff;color:#0969da;font-family:Consolas,'Malgun Gothic',monospace;font-size:11.5px;padding:4px 12px;border-top:1px solid #b6e3ff;border-bottom:1px solid #b6e3ff}
.empty{padding:20px;text-align:center;color:#57606a;border:1px solid #d0d7de;border-top:0;background:#f6f8fa}
.foot{margin-top:12px;font-size:11px;color:#8c959f;text-align:right}
</style>
</head>
<body>
<div class="hdr">
  <div class="hdr-left">
    <span class="fname">$(ConvertTo-HtmlSafe $Result.Left.Name)</span>
    <span class="arrow">-&gt;</span>
    <span class="fname">$(ConvertTo-HtmlSafe $Result.Right.Name)</span>
  </div>
  <div class="hdr-right">
    <span class="stat-add">+$($Result.Added)</span>
    <span class="stat-del">-$($Result.Removed)</span>
    <span class="stat-sim">유사도 $($Result.Similarity)%</span>
  </div>
</div>
$tableHtml
$emptyNotice
<div class="foot">$(ConvertTo-HtmlSafe (Get-LicenseWatermark))</div>
</body>
</html>
"@
}

function Export-DiffHtml($Result, [string]$OutPath) {
    $html = Build-GitHubDiffHtml $Result $true $false
    [IO.File]::WriteAllText($OutPath, $html, [Text.UTF8Encoding]::new($true))
}

function Get-AutoDiffPairs([string]$RootPath) {
    $pairs = [Collections.Generic.List[object]]::new()
    if (-not $RootPath -or -not [IO.Directory]::Exists($RootPath)) { return $pairs }
    try {
        $scan = if ($script:Cache -and $script:Cache.Root -eq $RootPath) { $script:Cache } else { Get-Scan $RootPath }
        if (-not $scan -or -not $scan.Files) { return $pairs }
        $groups = @{}
        foreach ($f in $scan.Files) {
            $ext = $f.Extension.ToLowerInvariant()
            if ($script:SensitiveDocExts -notcontains $ext) { continue }
            $base = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            $norm = ($base -replace $VersionRegex, '') -replace $CopyRegex, ''
            $norm = ($norm -replace '[\s_\-\(\)\[\]]+', '').ToLowerInvariant()
            if ($norm.Length -lt 2) { continue }
            $key = $norm + '|' + $ext
            if (-not $groups.ContainsKey($key)) { $groups[$key] = [Collections.Generic.List[IO.FileInfo]]::new() }
            $groups[$key].Add($f)
        }
        foreach ($k in $groups.Keys) {
            $list = $groups[$k]
            if ($list.Count -lt 2) { continue }
            $sorted = @($list | Sort-Object LastWriteTime)
            $oldF = $sorted[$sorted.Count - 2]
            $newF = $sorted[$sorted.Count - 1]
            $pairs.Add([pscustomobject]@{
                Label = ("{0}  ->  {1}" -f $oldF.Name, $newF.Name)
                OldPath = $oldF.FullName
                NewPath = $newF.FullName
            })
        }
    } catch {}
    return $pairs
}

function Show-DocumentDiffDialog {
    # 1) 표에서 선택/체크된 파일 2개가 있으면 자동 채우기
    $pre = [Collections.Generic.List[string]]::new()
    foreach ($r in @(Get-CheckedRows)) {
        $fp = [string]$r['전체경로']
        if ([IO.File]::Exists($fp) -and $pre.Count -lt 2) { $pre.Add($fp) }
    }
    if ($pre.Count -lt 2 -and $script:WpfWindow) {
        $wg = $script:WpfWindow.FindName('MainGrid')
        if ($wg -and $wg.SelectedItems) {
            foreach ($si in $wg.SelectedItems) {
                if ($si -and $si.Row) {
                    $fp = [string]$si.Row['전체경로']
                    if ([IO.File]::Exists($fp) -and -not $pre.Contains($fp) -and $pre.Count -lt 2) { $pre.Add($fp) }
                }
            }
        }
    }
    if ($pre.Count -lt 2 -and $grid -and $grid.SelectedRows) {
        foreach ($sr in $grid.SelectedRows) {
            if ($sr.DataBoundItem) {
                $fp = [string]$sr.DataBoundItem.Row['전체경로']
                if ([IO.File]::Exists($fp) -and -not $pre.Contains($fp) -and $pre.Count -lt 2) { $pre.Add($fp) }
            }
        }
    }
    if ($pre.Count -eq 2) {
        $i0 = Get-Item -LiteralPath $pre[0] -ErrorAction SilentlyContinue
        $i1 = Get-Item -LiteralPath $pre[1] -ErrorAction SilentlyContinue
        if ($i0 -and $i1 -and $i0.LastWriteTime -gt $i1.LastWriteTime) { $tmp = $pre[0]; $pre[0] = $pre[1]; $pre[1] = $tmp }
    }

    # 2) 현재 폴더에서 버전 쌍 자동 감지 (0클릭 즉시 비교 지원)
    $curRoot = if ($script:txtRoot -and $script:txtRoot.Text) { $script:txtRoot.Text.Trim() } else { [Environment]::GetFolderPath('DesktopDirectory') }
    $autoPairs = Get-AutoDiffPairs $curRoot
    if ($pre.Count -lt 2 -and $autoPairs.Count -gt 0) {
        $pre.Clear()
        $pre.Add($autoPairs[0].OldPath)
        $pre.Add($autoPairs[0].NewPath)
    }

    $dlg = [Windows.Forms.Form]::new()
    $dlg.Text = '문서 변경점 비교 (오프라인 Diff)'; $dlg.Size = '1080,760'; $dlg.MinimumSize = '920,620'; $dlg.StartPosition = 'CenterScreen'
    $dlg.BackColor = [Drawing.Color]::FromArgb(248, 250, 252)
    $dlg.Font = [Drawing.Font]::new('Malgun Gothic', 9.5)
    $dlg.AllowDrop = $true

    $topP = [Windows.Forms.Panel]::new(); $topP.Dock = 'Top'; $topP.Height = 162; $topP.BackColor = [Drawing.Color]::White; $topP.Padding = '16,12,16,10'

    # 자동 감지 버전 쌍 선택 바
    $lPair = [Windows.Forms.Label]::new(); $lPair.Text = '자동 감지 버전 쌍'; $lPair.Location = '16,14'; $lPair.Size = '118,24'; $lPair.ForeColor = [Drawing.Color]::FromArgb(37, 99, 235); $lPair.Font = [Drawing.Font]::new('Malgun Gothic', 9, [Drawing.FontStyle]::Bold)
    $cmbPair = [Windows.Forms.ComboBox]::new(); $cmbPair.Location = '138,11'; $cmbPair.Size = '760,26'; $cmbPair.DropDownStyle = 'DropDownList'; $cmbPair.Anchor = 'Top,Left,Right'
    if ($autoPairs.Count -gt 0) {
        foreach ($ap in $autoPairs) { [void]$cmbPair.Items.Add($ap.Label) }
        $cmbPair.SelectedIndex = 0
    } else {
        [void]$cmbPair.Items.Add('(현재 폴더에 자동 감지된 버전 쌍 없음 - 아래 칸을 클릭하거나 파일을 끌어다 놓으세요)')
        $cmbPair.SelectedIndex = 0
    }
    $bSwap = [Windows.Forms.Button]::new(); $bSwap.Text = '이전/최신 바꿈'; $bSwap.Location = '910,10'; $bSwap.Size = '134,28'; $bSwap.Anchor = 'Top,Right'; $bSwap.FlatStyle = 'Flat'; $bSwap.BackColor = [Drawing.Color]::FromArgb(241, 245, 249)

    $l1 = [Windows.Forms.Label]::new(); $l1.Text = '이전 문서 (A)'; $l1.Location = '16,50'; $l1.Size = '118,24'; $l1.ForeColor = [Drawing.Color]::FromArgb(51, 65, 85)
    $t1 = [Windows.Forms.TextBox]::new(); $t1.Location = '138,47'; $t1.Size = '760,26'; $t1.Anchor = 'Top,Left,Right'; $t1.ReadOnly = $true; $t1.Cursor = [Windows.Forms.Cursors]::Hand; $t1.BackColor = [Drawing.Color]::FromArgb(248, 250, 252); $t1.AllowDrop = $true
    $t1.Text = if ($pre.Count -ge 1) { $pre[0] } else { '(여기를 클릭해 이전 문서를 선택하거나 파일을 끌어다 놓으세요)' }
    $b1 = [Windows.Forms.Button]::new(); $b1.Text = '파일 선택'; $b1.Location = '910,46'; $b1.Size = '134,28'; $b1.Anchor = 'Top,Right'; $b1.FlatStyle = 'Flat'; $b1.BackColor = [Drawing.Color]::FromArgb(239, 246, 255); $b1.ForeColor = [Drawing.Color]::FromArgb(29, 78, 216)

    $l2 = [Windows.Forms.Label]::new(); $l2.Text = '최신 문서 (B)'; $l2.Location = '16,84'; $l2.Size = '118,24'; $l2.ForeColor = [Drawing.Color]::FromArgb(51, 65, 85)
    $t2 = [Windows.Forms.TextBox]::new(); $t2.Location = '138,81'; $t2.Size = '760,26'; $t2.Anchor = 'Top,Left,Right'; $t2.ReadOnly = $true; $t2.Cursor = [Windows.Forms.Cursors]::Hand; $t2.BackColor = [Drawing.Color]::FromArgb(248, 250, 252); $t2.AllowDrop = $true
    $t2.Text = if ($pre.Count -ge 2) { $pre[1] } else { '(여기를 클릭해 최신 문서를 선택하거나 파일을 끌어다 놓으세요)' }
    $b2 = [Windows.Forms.Button]::new(); $b2.Text = '파일 선택'; $b2.Location = '910,80'; $b2.Size = '134,28'; $b2.Anchor = 'Top,Right'; $b2.FlatStyle = 'Flat'; $b2.BackColor = [Drawing.Color]::FromArgb(239, 246, 255); $b2.ForeColor = [Drawing.Color]::FromArgb(29, 78, 216)

    $bGo = [Windows.Forms.Button]::new(); $bGo.Text = '변경점 다시 비교'; $bGo.Location = '138,118'; $bGo.Size = '138,30'; $bGo.FlatStyle = 'Flat'; $bGo.BackColor = [Drawing.Color]::FromArgb(29, 78, 216); $bGo.ForeColor = [Drawing.Color]::White; $bGo.Font = [Drawing.Font]::new('Malgun Gothic', 9, [Drawing.FontStyle]::Bold)
    $chkSplit = [Windows.Forms.CheckBox]::new(); $chkSplit.Text = '좌우 분할 (GitHub)'; $chkSplit.Location = '290,123'; $chkSplit.AutoSize = $true; $chkSplit.Checked = $true
    $chkOnly = [Windows.Forms.CheckBox]::new(); $chkOnly.Text = '변경 구간만 보기 (±3줄)'; $chkOnly.Location = '440,123'; $chkOnly.AutoSize = $true; $chkOnly.Checked = $true
    $bSave = [Windows.Forms.Button]::new(); $bSave.Text = 'HTML 보고서 저장'; $bSave.Location = '625,118'; $bSave.Size = '148,30'; $bSave.FlatStyle = 'Flat'; $bSave.BackColor = [Drawing.Color]::FromArgb(241, 245, 249); $bSave.Enabled = $false
    $topP.Controls.AddRange(@($lPair,$cmbPair,$bSwap,$l1,$t1,$b1,$l2,$t2,$b2,$bGo,$chkSplit,$chkOnly,$bSave))

    $lblSum = [Windows.Forms.Label]::new(); $lblSum.Dock = 'Top'; $lblSum.Height = 36; $lblSum.Padding = '16,9,16,6'; $lblSum.BackColor = [Drawing.Color]::FromArgb(246, 248, 250); $lblSum.ForeColor = [Drawing.Color]::FromArgb(31, 35, 40); $lblSum.Font = [Drawing.Font]::new('Malgun Gothic', 9, [Drawing.FontStyle]::Bold)
    $lblSum.Text = '안내: 위 칸을 클릭하거나 탐색기에서 문서를 끌어다 놓으면 GitHub 형식으로 변경점을 비교합니다.'

    $browser = [Windows.Forms.WebBrowser]::new()
    $browser.Dock = 'Fill'
    $browser.AllowWebBrowserDrop = $false
    $browser.IsWebBrowserContextMenuEnabled = $true
    $browser.ScriptErrorsSuppressed = $true
    $browser.DocumentText = '<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8"><meta http-equiv="X-UA-Compatible" content="IE=edge"><style>body{font-family:"Malgun Gothic",sans-serif;color:#57606a;background:#fff;margin:40px;text-align:center;font-size:13px}</style></head><body>비교할 두 문서를 선택하면 GitHub 스타일로 줄 단위 변경점이 표시됩니다.</body></html>'

    $state = @{ Result = $null; AutoPairs = $autoPairs; InitDir = $curRoot }
    $renderDiff = {
        $res = $state.Result
        if (-not $res) { return }
        $browser.DocumentText = Build-GitHubDiffHtml $res ([bool]$chkSplit.Checked) ([bool]$chkOnly.Checked)
    }

    $runCompare = {
        $p1 = $t1.Text.Trim(); $p2 = $t2.Text.Trim()
        if (-not ([IO.File]::Exists($p1) -and [IO.File]::Exists($p2))) { return }
        $bGo.Enabled = $false
        try {
            $res = Compare-DocumentTexts $p1 $p2
            $state.Result = $res
            $newer = if ($res.Right.LastWriteTime -ge $res.Left.LastWriteTime) { 'B(최신 문서)' } else { 'A(이전 문서)' }
            $lblSum.Text = ("유사도 {0}%  |  추가 +{1}줄 / 삭제 -{2}줄 / 동일 {3}줄  |  글자 수: A {4:N0}자 -> B {5:N0}자  |  최신: {6}" -f $res.Similarity, $res.Added, $res.Removed, $res.Equal, $res.LeftChars, $res.RightChars, $newer)
            & $renderDiff
            $bSave.Enabled = $true
        } catch {
            Show-Msg ('문서 비교 오류: ' + $_.Exception.Message) 'Error'
        } finally { $bGo.Enabled = $true }
    }

    $pickDoc = {
        param($targetBox)
        $o = [Windows.Forms.OpenFileDialog]::new()
        $o.Title = '비교할 문서 선택'
        $o.Filter = '지원 문서 (*.hwp;*.hwpx;*.docx;*.xlsx;*.pptx;*.pdf;*.txt;*.csv;*.md)|*.hwp;*.hwpx;*.docx;*.xlsx;*.pptx;*.pdf;*.txt;*.csv;*.md|모든 파일 (*.*)|*.*'
        if ([IO.File]::Exists($targetBox.Text)) { $o.InitialDirectory = [IO.Path]::GetDirectoryName($targetBox.Text) }
        elseif ([IO.Directory]::Exists($state.InitDir)) { $o.InitialDirectory = $state.InitDir }
        if ($o.ShowDialog($dlg) -eq 'OK') {
            $targetBox.Text = $o.FileName
            & $runCompare
        }
        $o.Dispose()
    }

    # 칸 클릭 OR 버튼 클릭 모두 즉시 탐색기 열기 + 선택 즉시 자동 비교
    $b1.Add_Click({ & $pickDoc $t1 })
    $b2.Add_Click({ & $pickDoc $t2 })
    $t1.Add_Click({ & $pickDoc $t1 })
    $t2.Add_Click({ & $pickDoc $t2 })

    # 드래그 앤 드롭 지원 (A칸, B칸, 창 전체)
    $dragEnterHandler = { param($s,$e) if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } }
    $t1.Add_DragEnter($dragEnterHandler)
    $t2.Add_DragEnter($dragEnterHandler)
    $dlg.Add_DragEnter($dragEnterHandler)
    $t1.Add_DragDrop({ param($s,$e) $fs = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop)); if ($fs.Count -ge 1) { $t1.Text = $fs[0]; if ($fs.Count -ge 2) { $t2.Text = $fs[1] }; & $runCompare } })
    $t2.Add_DragDrop({ param($s,$e) $fs = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop)); if ($fs.Count -ge 1) { $t2.Text = $fs[0]; & $runCompare } })
    $dlg.Add_DragDrop({ param($s,$e) $fs = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop)); if ($fs.Count -ge 2) { $t1.Text = $fs[0]; $t2.Text = $fs[1]; & $runCompare } elseif ($fs.Count -eq 1) { if (-not [IO.File]::Exists($t1.Text)) { $t1.Text = $fs[0] } else { $t2.Text = $fs[0] }; & $runCompare } })

    # 자동 감지 버전 쌍 선택 시 즉시 비교
    $cmbPair.Add_SelectedIndexChanged({
        if ($state.AutoPairs.Count -gt 0 -and $cmbPair.SelectedIndex -ge 0 -and $cmbPair.SelectedIndex -lt $state.AutoPairs.Count) {
            $pair = $state.AutoPairs[$cmbPair.SelectedIndex]
            $t1.Text = $pair.OldPath
            $t2.Text = $pair.NewPath
            & $runCompare
        }
    })
    $bSwap.Add_Click({ $tmp = $t1.Text; $t1.Text = $t2.Text; $t2.Text = $tmp; & $runCompare })
    $chkSplit.Add_CheckedChanged({ & $renderDiff })
    $chkOnly.Add_CheckedChanged({ & $renderDiff })
    $bGo.Add_Click({
        if (-not [IO.File]::Exists($t1.Text.Trim()) -or -not [IO.File]::Exists($t2.Text.Trim())) { Show-Msg '비교할 두 파일을 모두 선택해 주세요. (위 칸을 클릭하면 탐색기가 열립니다.)'; return }
        & $runCompare
    })
    $bSave.Add_Click({
        if (-not (Assert-LicensedAction '문서 비교 HTML 보고서 저장')) { return }
        if (-not $state.Result) { return }
        $s = [Windows.Forms.SaveFileDialog]::new(); $s.Filter = 'HTML 문서 (*.html)|*.html'; $s.FileName = '문서비교_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.html'
        if ($s.ShowDialog($dlg) -eq 'OK') { Export-DiffHtml $state.Result $s.FileName; Show-Msg ('저장 완료: ' + $s.FileName) }
        $s.Dispose()
    })

    $dlg.Controls.AddRange(@($browser, $lblSum, $topP))
    if ($pre.Count -eq 2) { $dlg.Add_Shown({ & $runCompare }) }
    [void](Show-ModalDialog $dlg)
    $browser.Dispose()
    $dlg.Dispose()
}

function Initialize-BackupUX {
    $script:RestoreButton=New-TplButton '3. PC 복원' '백업 목록으로 원위치 복원합니다. 기존 파일은 덮어쓰지 않습니다.' {Show-PcRestore}
    $script:BackupButton=New-TplButton '2. PC 백업' '선택한 자료를 복사하고 내용을 확인합니다. D:\백업폴더에 원래 폴더 구조와 위치 목록을 남깁니다.' {Show-UpgradeBackup}
    $script:RecommendButton.Text='1. 파일 정리'
    foreach($button in @($script:RestoreButton,$script:BackupButton,$script:RecommendButton)) {
        $button.Size='300,44';$button.TextAlign='MiddleCenter';$button.Padding='0,0,0,0';$button.Margin='3,3,3,3'
        $button.Font=[Drawing.Font]::new('Malgun Gothic',10,[Drawing.FontStyle]::Bold)
    }
    $script:BackupButton.FlatStyle=$script:RecommendButton.FlatStyle
    $script:BackupButton.UseVisualStyleBackColor=$script:RecommendButton.UseVisualStyleBackColor
    $script:BackupButton.BackColor=$script:RecommendButton.BackColor;$script:BackupButton.ForeColor=$script:RecommendButton.ForeColor
    $script:BackupButton.FlatAppearance.BorderSize=$script:RecommendButton.FlatAppearance.BorderSize
    $script:BackupButton.FlatAppearance.BorderColor=$script:RecommendButton.FlatAppearance.BorderColor
    $script:BackupButton.FlatAppearance.MouseOverBackColor=$script:RecommendButton.FlatAppearance.MouseOverBackColor
    $script:BackupButton.FlatAppearance.MouseDownBackColor=$script:RecommendButton.FlatAppearance.MouseDownBackColor
    $script:BackupButton.Add_EnabledChanged({param($sender,$e)
        if(-not [Windows.Forms.SystemInformation]::HighContrast) {
            if($sender.Enabled){$sender.BackColor=[Drawing.Color]::FromArgb(36,91,145);$sender.ForeColor=[Drawing.Color]::White;$sender.FlatAppearance.BorderColor=[Drawing.Color]::FromArgb(25,70,111)}
            else{$sender.BackColor=[Drawing.SystemColors]::Control;$sender.ForeColor=[Drawing.SystemColors]::GrayText;$sender.FlatAppearance.BorderColor=[Drawing.SystemColors]::ControlDark}
        }
    })
    $hero=$script:RecommendButton.Parent;$hero.Height=88
    $script:SummarySub.Top=42;$script:SummarySub.Height=40
    $script:RestoreButton.FlatStyle=$script:BackupButton.FlatStyle
    $script:RestoreButton.BackColor=$script:BackupButton.BackColor
    $script:RestoreButton.ForeColor=$script:BackupButton.ForeColor
    $hero.Controls.Add($script:RestoreButton)
    $hero.Controls.Add($script:BackupButton)
    $script:RecommendButton.TabIndex=0;$script:BackupButton.TabIndex=1;$script:RestoreButton.TabIndex=2
    $hero.Add_Resize({Layout-MainBackupActions})
    Layout-MainBackupActions
    $script:LockButtons+=@($script:BackupButton,$script:RestoreButton)
}

if ($NoUI) { return }

$form = New-Object System.Windows.Forms.Form

$form.Size = New-Object System.Drawing.Size(1300, 800)
$form.MinimumSize = New-Object System.Drawing.Size(1000, 600)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Malgun Gothic', 9)
$tip = New-Object System.Windows.Forms.ToolTip

# 위쪽: 폴더 선택 + 기준값
$top = New-Object System.Windows.Forms.Panel
$top.Dock = 'Top'; $top.Height = 100

$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = '정리할 폴더'; $lbl.Location = '12,14'; $lbl.AutoSize = $true

$txtRoot = New-Object System.Windows.Forms.TextBox
$txtRoot.Location = '95,10'; $txtRoot.Width = 640
$txtRoot.Text = [Environment]::GetFolderPath('MyDocuments')

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = '찾아보기...'; $btnBrowse.Location = '745,8'; $btnBrowse.Size = '95,27'
$btnBrowse.Add_Click({ Invoke-Safe {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '정리할 폴더를 고르세요'
    if ([IO.Directory]::Exists($txtRoot.Text)) { $dlg.SelectedPath = $txtRoot.Text }
    if ((Show-ModalDialog $dlg) -eq [System.Windows.Forms.DialogResult]::OK) { $txtRoot.Text = $dlg.SelectedPath; $script:Cache = $null }
} })

$btnRescan = New-Object System.Windows.Forms.Button
$btnRescan.Text = '새로 읽기'; $btnRescan.Location = '845,8'; $btnRescan.Size = '85,27'
$btnRescan.Add_Click({ $script:Cache = $null; Set-Status '다음 찾기 때 폴더를 처음부터 다시 읽습니다.' })
$tip.SetToolTip($btnRescan, '다른 프로그램에서 파일을 바꿨다면 눌러 주세요.')

$btnOpenRoot = New-Object System.Windows.Forms.Button
$btnOpenRoot.Text = '폴더 열기'; $btnOpenRoot.Location = '935,8'; $btnOpenRoot.Size = '85,27'
$btnOpenRoot.Add_Click({ Invoke-Safe { $r = Get-Root; if ($r) { Open-InExplorer $r } } })
$tip.SetToolTip($btnOpenRoot, '정리할 폴더를 탐색기로 엽니다.')

$lblK = New-Object System.Windows.Forms.Label
$lblK.Text = '중복일 때 남길 파일'; $lblK.Location = '425,45'; $lblK.AutoSize = $true
$cmbKeep = New-Object System.Windows.Forms.ComboBox
$cmbKeep.Location = '550,41'; $cmbKeep.Width = 230; $cmbKeep.DropDownStyle = 'DropDownList'
[void]$cmbKeep.Items.AddRange(@('정리된 위치의 파일 (추천)', '가장 오래된 파일', '가장 최근 파일', '경로가 가장 짧은 파일'))
$cmbKeep.SelectedIndex = 0
$tip.SetToolTip($cmbKeep, "추천: '복사본' 이름이 아니고 다운로드·바탕화면·카톡 받은 파일 같은 곳이 아닌, 제자리에 있는 파일을 남깁니다.")

$chkOpen = New-Object System.Windows.Forms.CheckBox
$chkOpen.Text = '작업 후 결과 폴더를 탐색기로 열기'; $chkOpen.Location = '260,76'; $chkOpen.AutoSize = $true
$chkOpen.Checked = $true

$lblL = New-Object System.Windows.Forms.Label
$lblL.Text = '큰 파일 기준(MB)'; $lblL.Location = '12,45'; $lblL.AutoSize = $true
$numLarge = New-Object System.Windows.Forms.NumericUpDown
$numLarge.Location = '120,42'; $numLarge.Width = 70; $numLarge.Minimum = 1; $numLarge.Maximum = 100000; $numLarge.Value = 100

$lblO = New-Object System.Windows.Forms.Label
$lblO.Text = '오래된 파일 기준(년)'; $lblO.Location = '215,45'; $lblO.AutoSize = $true
$numOld = New-Object System.Windows.Forms.NumericUpDown
$numOld.Location = '345,42'; $numOld.Width = 55; $numOld.Minimum = 1; $numOld.Maximum = 50; $numOld.Value = 3

$lblM = New-Object System.Windows.Forms.Label
$lblM.Text = '중복 검사 최소 크기(KB)'; $lblM.Location = '12,77'; $lblM.AutoSize = $true
$numMinDup = New-Object System.Windows.Forms.NumericUpDown
$numMinDup.Location = '160,74'; $numMinDup.Width = 70; $numMinDup.Minimum = 0; $numMinDup.Maximum = 1000000; $numMinDup.Value = 0
$tip.SetToolTip($numMinDup, '이보다 작은 파일은 중복 검사에서 뺍니다. (아이콘 같은 작은 파일은 지워도 공간이 거의 안 늘고, 문서에 딸린 경우가 많음) 0 = 모두 검사')

$top.Controls.AddRange(@($lbl, $txtRoot, $btnBrowse, $btnRescan, $btnOpenRoot, $lblL, $numLarge, $lblO, $numOld, $lblK, $cmbKeep, $lblM, $numMinDup, $chkOpen))

# 안내 줄
$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Dock = 'Top'; $lblInfo.Height = 46; $lblInfo.Padding = New-Object System.Windows.Forms.Padding(12, 5, 0, 0)
$lblInfo.BackColor = [System.Drawing.Color]::FromArgb(240, 245, 252)
$lblInfo.Text = "문서·사진·동영상·음악·압축 파일만 다룹니다. 프로그램·드라이버가 들어 있는 폴더는 통째로 건너뜁니다.`n왼쪽에서 찾을 항목을 누르세요. 체크된 것만 아래 버튼으로 처리합니다. (여러 줄 선택 후 스페이스바 = 체크 전환, 더블클릭 = 파일 위치 열기)"

# 왼쪽: 찾기 버튼
$left = New-Object System.Windows.Forms.FlowLayoutPanel
$left.Dock = 'Left'; $left.Width = 205; $left.FlowDirection = 'TopDown'; $left.WrapContents = $false
$left.Padding = New-Object System.Windows.Forms.Padding(8); $left.AutoScroll = $true

function New-Header([string]$t) {
    $h = New-Object System.Windows.Forms.Label
    $h.Text = $t; $h.AutoSize = $false; $h.Size = '180,26'; $h.TextAlign = 'BottomLeft'
    $h.Font = New-Object System.Drawing.Font('Malgun Gothic', 9, [System.Drawing.FontStyle]::Bold)
    return $h
}
function New-TplButton([string]$t, [string]$tipText, [scriptblock]$action) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $t; $b.Size = '180,38'; $b.TextAlign = 'MiddleLeft'; $b.Padding = New-Object System.Windows.Forms.Padding(6, 0, 0, 0)
    $tip.SetToolTip($b, $tipText)
    $b.Tag = $action
    $b.Add_Click({ Invoke-Safe $this.Tag })
    return $b
}

# 카테고리별 버튼: 제목, 그 아래 버튼들
$categories = @(
    @('한 번에', @(
        ,@('중복 검토 시작',      '정확한 중복 후보를 찾습니다. 기본 선택 없이 검토합니다.',     { Run-Batch })
    )),
    @('바탕화면 정리 (모찌)', @(
        @('바탕화면 바로 정리',   'Windows 바탕화면 폴더를 즉시 스캔해 정리 추천',        { Start-DesktopQuickScan }),
        @('바탕화면 잔소리 위젯', '우측 하단 모찌 캐릭터 켜기/끄기 (새 파일 실시간 감시)', { Toggle-DesktopWidget })
    )),
    @('중복·사본·버전 체크', @(
        @('중복 파일',        '내용이 완전히 같은 파일 (이름이 달라도 찾음)',              { Find-Duplicates }),
        @('사본 이름 파일',   '"- 복사본", "(2)" 같은 이름의 파일',                        { Find-CopyNames }),
        @('유사 이름', '이름이 비슷한 파일을 찾습니다. 내용을 확인한 후 선택하세요.', { Find-Similar }),
        @('유사 문서 내용', 'TXT·CSV·DOCX·XLSX·PPTX·HWPX 텍스트 유사 후보', { Find-Similar $true }),
        @('유사 사진', '모습이 비슷한 사진을 찾아 함께 보여 줍니다.', { Find-SimilarImages }),
        @('여러 버전 파일',   '"v1, v2", "최종", "수정본"처럼 버전만 다른 파일 묶음',      { Find-Versions })
    )),
    @('불필요한 파일', @(
        @('임시·쓰레기 파일', '~$ 잠금 파일, 한글 자동저장, Thumbs.db 등',                 { Find-Junk }),
        @('빈 폴더',          '파일이 하나도 없는 폴더',                                   { Find-EmptyDirs })
    )),
    @('용량·기간', @(
        @('폴더별 용량', '검사 대상 파일의 하위 폴더 포함 용량 상위 30개', { Show-FolderUsage }),
        @('정리 안내', '오프라인 디스크 정리와 기록물 보존 안내', { Show-DiskHelp }),
        @('큰 파일',          '위쪽에서 정한 크기 이상인 파일',                            { Find-Large }),
        @('오래된 파일 (30일+)', '30일 이상 수정 안 한 파일 (다운로드 폴더 정리용)',      { Find-OldDays 30 }),
        @('오래된 파일 (연 단위)', '위쪽에서 정한 연수 동안 수정 안 한 파일',                 { Find-Old })
    )),
    @('폴더 자동 분류', @(
        @('사진 날짜별 정리', '사진을 촬영일 기준 연도/월 폴더로 정리할 계획 만들기',      { Plan-Photos }),
        @('문서 종류별 정리', '한글/엑셀/PDF 등 종류별 폴더로 정리할 계획 만들기',         { Plan-Docs })
    )),
    @('보안·인수인계·비교', @(
        @('개인정보·민감정보 점검', '문서 본문에서 주민번호·전화·계좌·이메일 패턴 탐지',   { Find-SensitiveInfo }),
        @('인수인계 패키지 생성',   '중복·임시 제거 + 구버전 분리 + HTML/CSV 목차 패키지', { Show-HandoverPackDialog }),
        @('문서 변경점 비교 (Diff)', '두 문서(HWP·DOCX·PDF·TXT)의 바뀐 문장 하이라이트', { Show-DocumentDiffDialog }),
        @('라이선스 등록·정보',     '이 PC 기기 코드 확인 및 오프라인 정식 라이선스 등록', { [void](Show-LicenseDialog) })
    ))
)
$tplButtons = New-Object System.Collections.ArrayList
foreach ($cat in $categories) {
    $left.Controls.Add((New-Header $cat[0]))
    foreach ($def in $cat[1]) {
        $b = New-TplButton $def[0] $def[1] $def[2]
        [void]$tplButtons.Add($b)
        $left.Controls.Add($b)
    }
}
# 일괄 정리 버튼은 눈에 띄게
$tplButtons[0].BackColor = [System.Drawing.Color]::FromArgb(222, 235, 255)
$tplButtons[0].Font = New-Object System.Drawing.Font('Malgun Gothic', 9.5, [System.Drawing.FontStyle]::Bold)
$tplButtons[0].Height = 44

# 가운데: 결과 표
$grid = New-Object System.Windows.Forms.DataGridView
$grid.Dock = 'Fill'
$grid.AllowUserToAddRows = $false
$grid.AllowUserToDeleteRows = $false
$grid.RowHeadersVisible = $false
$grid.SelectionMode = 'FullRowSelect'
$grid.MultiSelect = $true
$grid.BackgroundColor = [System.Drawing.Color]::White
$grid.AutoGenerateColumns = $true
$grid.Add_DataError({ param($s, $e) $e.ThrowException = $false; Write-ErrLog '표 표시 오류' $e.Exception.ToString() })
$grid.Add_CurrentCellDirtyStateChanged({ try { if ($grid.IsCurrentCellDirty) { [void]$grid.CommitEdit('CurrentCellChange') } } catch { Write-ErrLog '체크 반영' $_.Exception.ToString() } })
$grid.Add_CellValueChanged({
    param($s, $e)
    try {
    if ($script:Suspend -or $e.RowIndex -lt 0) { return }
    if ($grid.Columns[$e.ColumnIndex].Name -ne '선택') { return }
    $row = $grid.Rows[$e.RowIndex].DataBoundItem.Row
    $mb = [double]$row['크기(MB)']
    if ($row['선택']) { $script:SelCount++; $script:SelMB += $mb } else { $script:SelCount--; $script:SelMB -= $mb }
    Show-Count
    } catch { Write-ErrLog '체크 개수 갱신' $_.Exception.ToString() }
})
$grid.Add_KeyDown({
    param($s, $e)
    if ($script:Busy) { return }
    if ($e.KeyCode -eq 'Space' -and $grid.SelectedRows.Count -gt 1) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        $new = -not [bool]$grid.SelectedRows[0].DataBoundItem.Row['선택']
        $script:Suspend = $true
        try { foreach ($gr in $grid.SelectedRows) { if(-not ([string]$gr.DataBoundItem.Row['비고']).StartsWith('남김')) { $gr.DataBoundItem.Row['선택'] = $new } } }
        catch { Write-ErrLog '여러 줄 체크' $_.Exception.ToString() }
        $script:Suspend = $false
        Update-Count
    }
})
$grid.Add_ColumnWidthChanged({
    param($s,$e)
    if($script:FormattingColumns -or -not $script:ColumnSizingReady -or -not $e.Column) { return }
    if($null -eq $script:ColumnWidths) { $script:ColumnWidths=@{} }
    $script:ColumnWidths[$e.Column.Name]=$e.Column.Width
})
$grid.Add_CellToolTipTextNeeded({
    param($s,$e)
    if($e.RowIndex -lt 0 -or $e.ColumnIndex -lt 0) { return }
    $bound=$grid.Rows[$e.RowIndex].DataBoundItem
    if($bound -and $grid.Columns[$e.ColumnIndex].Name -ne '선택') { $e.ToolTipText=[string]$bound.Row[$grid.Columns[$e.ColumnIndex].Name] }
})
$grid.Add_SelectionChanged({ Update-PathPreview })
$grid.Add_CellDoubleClick({
    param($s, $e)
    if ($e.RowIndex -lt 0) { return }
    try {
        $p = [string]$grid.Rows[$e.RowIndex].DataBoundItem.Row['전체경로']
        if (Test-PathAny $p) { Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $p) }
    } catch { Write-ErrLog '파일 위치 열기' $_.Exception.ToString() }
})

# 아래: 실행 버튼
$bottom = New-Object System.Windows.Forms.FlowLayoutPanel
$bottom.Dock = 'Bottom'; $bottom.Height = 90; $bottom.Padding = New-Object System.Windows.Forms.Padding(8, 8, 8, 4)

function New-ActButton([string]$t, [int]$w, [scriptblock]$action) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $t; $b.Size = New-Object System.Drawing.Size($w, 34)
    $b.Tag = $action
    $b.Add_Click({ Invoke-Safe $this.Tag })
    return $b
}
$btnAll    = New-ActButton '전체 체크'   85  { Set-AllChecks $true }
$btnNone   = New-ActButton '전체 해제'   85  { Set-AllChecks $false }
$btnExKeep = New-ActButton '남김 빼고 모두 체크' 145 { Set-ChecksExceptKeep }
$btnTrash  = New-ActButton '체크 항목 → _삭제예정 폴더로' 210 { Action-ToTrashFolder }
$btnTrash.BackColor = [System.Drawing.Color]::FromArgb(255, 236, 210)
$btnOrg    = New-ActButton '정리 실행 (이동할 위치로)' 185 { Action-Organize }
$btnOrg.BackColor = [System.Drawing.Color]::FromArgb(220, 240, 220)
$btnMove   = New-ActButton '체크 항목 다른 폴더로...' 170 { Action-MoveTo }
$btnBin    = New-ActButton '최종 폐기 안내' 150 { Action-Recycle }
$btnExport = New-ActButton '목록 저장(엑셀용)' 135 { Action-Export }
$btnUndo   = New-ActButton '마지막 작업 되돌리기' 150 { Action-Undo }
$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = '중지'; $btnStop.Size = '70,34'; $btnStop.Enabled = $false
$btnStop.Add_Click({ $script:Cancel = $true; Set-Status '중지하는 중...' })

$tip.SetToolTip($btnTrash, '가장 안전한 방법. 원래 구조 그대로 _삭제예정 폴더로 옮겨 두고, 나중에 직접 지웁니다.')
$tip.SetToolTip($btnOrg, '[사진 날짜별 정리]/[문서 종류별 정리] 결과를 실제로 옮깁니다.')
$tip.SetToolTip($btnUndo, '이 도우미로 옮긴 마지막 작업을 원래대로 돌려놓습니다.')

$bottom.Controls.AddRange(@($btnAll, $btnNone, $btnExKeep, $btnTrash, $btnOrg, $btnMove, $btnBin, $btnExport, $btnUndo, $btnStop))

# 상태 표시줄
$status = New-Object System.Windows.Forms.StatusStrip
$statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabel.Spring = $true; $statusLabel.TextAlign = 'MiddleLeft'; $statusLabel.Text = '준비'
$countLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
[void]$status.Items.Add($statusLabel)
[void]$status.Items.Add($countLabel)

$script:LockButtons = @($tplButtons) + @($numLarge, $numOld, $numMinDup, $btnAll, $btnNone, $btnExKeep, $btnTrash, $btnOrg, $btnMove, $btnBin, $btnExport, $btnUndo, $btnBrowse, $btnRescan, $btnOpenRoot, $cmbKeep)

# 도킹 순서: 먼저 넣은 것이 나중에 배치됨 (표가 남은 공간을 채움)
$form.Controls.Add($grid)
$form.Controls.Add($left)
$form.Controls.Add($lblInfo)
$form.Controls.Add($top)
$form.Controls.Add($bottom)
$form.Controls.Add($status)

$grid.DataSource = $table
Format-Grid
Show-Count

Initialize-CleanerUX
Initialize-DocumentFolderUX
Initialize-ClassicAppearance
Initialize-CleanupUX
Initialize-SimilarityUX
Initialize-BackupUX
[void](Load-OfflineLicense)
$script:Busy = $false
$form.Add_FormClosing({
    param($s, $e)
    if ($script:Busy) {
        # 작업 도중 닫으면 파일이 옮겨지다 마는 일이 생기므로, 먼저 멈추게 함
        $script:Cancel = $true
        $e.Cancel = $true
        Set-Status '작업을 멈추는 중입니다. 멈춘 뒤 다시 닫아 주세요.'
    }
})
try {
    if ($BuildOnly) { return }; [void]$form.ShowDialog()
} catch {
    Write-ErrLog '프로그램 종료 오류' ($_.Exception.ToString() + "`r`n" + $_.ScriptStackTrace)
    [void][System.Windows.Forms.MessageBox]::Show(("프로그램이 오류로 닫혔습니다.`n`n{0}`n`n오류 기록: {1}" -f $_.Exception.Message, $script:ErrLog), '파일 정리 도우미', 'OK', 'Error')
}

finally { Stop-DesktopWidget; Reset-SimilaritySession; Stop-PdfWorker }