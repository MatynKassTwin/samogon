// Minimal D3D11 compute host (no wgpu available on this machine): runs precompiled (fxc) compute shaders in order,
// binds the ChanceScale resources by register, reads the output buffer back and times each pass with GPU timestamps.
// Build: csc /nologo /unsafe /out:d3dhost.exe d3dhost.cs      (C:/Windows/Microsoft.NET/Framework64/v4.0.30319/csc.exe)
// Run:   d3dhost.exe --dir D --tex W H --out W H --filtstride B --lutstride B --pass a.cso gx gy [--pass ...] [--bench N]
// Files in D: params.bin (b0), tex.bin (rgba32f, tex W x H), filt.bin (t1, structured, stride filtstride bytes),
// lut.bin (t2), tab.bin (b1, optional). Writes D/out.bin (float4 per output pixel).
using System; using System.IO; using System.Collections.Generic; using System.Diagnostics; using System.Runtime.InteropServices;
class H {
  [DllImport("d3d11.dll")] static extern int D3D11CreateDevice(IntPtr a, int dt, IntPtr sw, uint fl, IntPtr lv, uint n, uint sdk, out IntPtr dev, out int flv, out IntPtr ctx);
  [StructLayout(LayoutKind.Sequential)] struct BufDesc { public uint ByteWidth, Usage, Bind, Cpu, Misc, Stride; }
  [StructLayout(LayoutKind.Sequential)] struct TexDesc { public uint W, H, Mips, Arr, Fmt, SC, SQ, Usage, Bind, Cpu, Misc; }
  [StructLayout(LayoutKind.Sequential)] struct Sub { public IntPtr P; public uint Pitch, Slice; }
  [StructLayout(LayoutKind.Sequential)] struct Mapped { public IntPtr P; public uint Row, Depth; }
  [StructLayout(LayoutKind.Sequential)] struct ViewDesc { public uint Fmt, Dim, First, Num, Flags, pad1, pad2, pad3; }
  [StructLayout(LayoutKind.Sequential)] struct QDesc { public uint Q, Misc; }
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateBuffer(IntPtr s, ref BufDesc d, IntPtr init, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateTex2D(IntPtr s, ref TexDesc d, ref Sub init, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateView(IntPtr s, IntPtr res, ref ViewDesc d, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateViewNull(IntPtr s, IntPtr res, IntPtr d, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateCS(IntPtr s, byte[] code, UIntPtr len, IntPtr link, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateQuery(IntPtr s, ref QDesc d, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void CSSetShader(IntPtr s, IntPtr sh, IntPtr ci, uint n);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void CSSetPtrs(IntPtr s, uint start, uint n, IntPtr[] p);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void CSSetUAV(IntPtr s, uint start, uint n, IntPtr[] p, IntPtr counts);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void Dispatch(IntPtr s, uint x, uint y, uint z);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void QCall(IntPtr s, IntPtr q);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetData(IntPtr s, IntPtr q, IntPtr data, uint size, uint flags);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int Map(IntPtr s, IntPtr r, uint sub, uint type, uint flags, out Mapped m);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void Unmap(IntPtr s, IntPtr r, uint sub);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void CopyRes(IntPtr s, IntPtr d, IntPtr src);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int QI(IntPtr s, ref Guid g, out IntPtr o);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetAdapter(IntPtr s, out IntPtr a);
  [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetDesc(IntPtr s, IntPtr d);
  static T F<T>(IntPtr o, int i) { IntPtr vt = Marshal.ReadIntPtr(o); return (T)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, i * IntPtr.Size), typeof(T)); }
  static void Chk(int hr, string w) { if (hr < 0) throw new Exception(w + " failed 0x" + hr.ToString("X")); }
  static IntPtr dev, ctx;
  static IntPtr Buf(uint bytes, uint bind, uint stride, byte[] data, uint usage = 0, uint cpu = 0) {
    var d = new BufDesc { ByteWidth = (bytes + 15) & ~15u, Usage = usage, Bind = bind, Cpu = cpu, Misc = stride > 0 ? 0x40u : 0, Stride = stride };
    IntPtr o; IntPtr init = IntPtr.Zero; GCHandle gh = default(GCHandle);
    Sub s = new Sub();
    if (data != null) { byte[] pad = new byte[d.ByteWidth]; Array.Copy(data, pad, data.Length); gh = GCHandle.Alloc(pad, GCHandleType.Pinned); s.P = gh.AddrOfPinnedObject(); init = Marshal.AllocHGlobal(16); Marshal.StructureToPtr(s, init, false); }
    Chk(F<CreateBuffer>(dev, 3)(dev, ref d, init, out o), "CreateBuffer");
    if (gh.IsAllocated) gh.Free();
    return o;
  }
  static IntPtr SRV(IntPtr b, uint n) { var v = new ViewDesc { Fmt = 0, Dim = 1, First = 0, Num = n }; IntPtr o; Chk(F<CreateView>(dev, 7)(dev, b, ref v, out o), "SRV"); return o; }
  static IntPtr UAV(IntPtr b, uint n) { var v = new ViewDesc { Fmt = 0, Dim = 1, First = 0, Num = n }; IntPtr o; Chk(F<CreateView>(dev, 8)(dev, b, ref v, out o), "UAV"); return o; }
  static byte[] Rd(string dir, string n) { string p = Path.Combine(dir, n); return File.Exists(p) ? File.ReadAllBytes(p) : new byte[16]; }
  static int Main(string[] a) {
    string dir = "."; uint tw = 0, th = 0, ow = 0, oh = 0, fs = 4, ls = 16; int bench = 0;
    var passes = new List<string[]>();
    for (int i = 0; i < a.Length; i++) {
      if (a[i] == "--dir") dir = a[++i];
      else if (a[i] == "--tex") { tw = uint.Parse(a[++i]); th = uint.Parse(a[++i]); }
      else if (a[i] == "--out") { ow = uint.Parse(a[++i]); oh = uint.Parse(a[++i]); }
      else if (a[i] == "--filtstride") fs = uint.Parse(a[++i]);
      else if (a[i] == "--lutstride") ls = uint.Parse(a[++i]);
      else if (a[i] == "--bench") bench = int.Parse(a[++i]);
      else if (a[i] == "--pass") { passes.Add(new[] { a[i + 1], a[i + 2], a[i + 3] }); i += 3; }
    }
    int fl; Chk(D3D11CreateDevice(IntPtr.Zero, 1, IntPtr.Zero, 0, IntPtr.Zero, 0, 7, out dev, out fl, out ctx), "D3D11CreateDevice");
    try { // adapter name
      Guid g = new Guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c"); IntPtr dxgi, ad; F<QI>(dev, 0)(dev, ref g, out dxgi);
      F<GetAdapter>(dxgi, 7)(dxgi, out ad); IntPtr mem = Marshal.AllocHGlobal(512); F<GetDesc>(ad, 8)(ad, mem);
      Console.WriteLine("GPU: " + Marshal.PtrToStringUni(mem) + " (feature level 0x" + fl.ToString("X") + ")");
    } catch (Exception e) { Console.WriteLine("adapter name n/a: " + e.Message); }
    byte[] prm = Rd(dir, "params.bin"), tex = Rd(dir, "tex.bin"), filt = Rd(dir, "filt.bin"), lut = Rd(dir, "lut.bin"), tab = Rd(dir, "tab.bin");
    IntPtr bP = Buf((uint)prm.Length, 4, 0, prm), bT = Buf((uint)tab.Length, 4, 0, tab);
    IntPtr tx; { var td = new TexDesc { W = tw, H = th, Mips = 1, Arr = 1, Fmt = 2, SC = 1, SQ = 0, Usage = 0, Bind = 8 };
      GCHandle gh = GCHandle.Alloc(tex, GCHandleType.Pinned); var s = new Sub { P = gh.AddrOfPinnedObject(), Pitch = tw * 16, Slice = tw * th * 16 };
      Chk(F<CreateTex2D>(dev, 5)(dev, ref td, ref s, out tx), "Texture2D"); gh.Free(); }
    IntPtr tv; { Chk(F<CreateViewNull>(dev, 7)(dev, tx, IntPtr.Zero, out tv), "tex SRV"); }
    IntPtr bF = Buf((uint)filt.Length, 8, fs, filt), bL = Buf((uint)lut.Length, 8, ls, lut);
    IntPtr sF = SRV(bF, (uint)filt.Length / fs), sL = SRV(bL, (uint)lut.Length / ls);
    uint npx = ow * oh;
    IntPtr bY = Buf(npx * 12, 0x80, 4, null), bJ = Buf(npx * 12, 0x80, 4, null), bO = Buf(npx * 16, 0x80, 16, null), bK = Buf(Math.Max(tw * th, 1) * 4, 0x80, 4, null);
    IntPtr uY = UAV(bY, npx * 3), uJ = UAV(bJ, npx * 3), uO = UAV(bO, npx), uK = UAV(bK, Math.Max(tw * th, 1));
    var shaders = new List<IntPtr>();
    foreach (var p in passes) { byte[] code = File.ReadAllBytes(p[0]); IntPtr sh; Chk(F<CreateCS>(dev, 18)(dev, code, (UIntPtr)code.Length, IntPtr.Zero, out sh), "CreateComputeShader " + p[0]); shaders.Add(sh); }
    F<CSSetPtrs>(ctx, 71)(ctx, 0, 2, new[] { bP, bT });
    F<CSSetPtrs>(ctx, 67)(ctx, 0, 3, new[] { tv, sF, sL });
    F<CSSetUAV>(ctx, 68)(ctx, 0, 4, new[] { uY, uJ, uO, uK }, IntPtr.Zero);
    Action frame = () => { for (int i = 0; i < passes.Count; i++) { F<CSSetShader>(ctx, 69)(ctx, shaders[i], IntPtr.Zero, 0); F<Dispatch>(ctx, 41)(ctx, uint.Parse(passes[i][1]), uint.Parse(passes[i][2]), 1); } };
    frame();
    // readback
    IntPtr st = Buf(npx * 16, 0, 0, null, 3, 0x20000); F<CopyRes>(ctx, 47)(ctx, st, bO);
    Mapped m; Chk(F<Map>(ctx, 14)(ctx, st, 0, 1, 0, out m), "Map"); byte[] o = new byte[npx * 16]; Marshal.Copy(m.P, o, 0, o.Length); F<Unmap>(ctx, 15)(ctx, st, 0);
    File.WriteAllBytes(Path.Combine(dir, "out.bin"), o);
    if (bench > 0) {
      int np = passes.Count; IntPtr[] q = new IntPtr[np + 1]; IntPtr dq; var qd = new QDesc { Q = 3 }; Chk(F<CreateQuery>(dev, 24)(dev, ref qd, out dq), "disjoint");
      for (int i = 0; i <= np; i++) { var t = new QDesc { Q = 2 }; Chk(F<CreateQuery>(dev, 24)(dev, ref t, out q[i]), "ts"); }
      IntPtr buf = Marshal.AllocHGlobal(32);
      for (int i = 0; i < 10; i++) frame();
      var runs = new List<double[]>();
      for (int rep = 0; rep < 3; rep++) {
        double[] tot = new double[np]; int good = 0;
        for (int n = 0; n < bench; n++) {
          F<QCall>(ctx, 27)(ctx, dq); F<QCall>(ctx, 28)(ctx, q[0]);
          for (int i = 0; i < np; i++) { F<CSSetShader>(ctx, 69)(ctx, shaders[i], IntPtr.Zero, 0); F<Dispatch>(ctx, 41)(ctx, uint.Parse(passes[i][1]), uint.Parse(passes[i][2]), 1); F<QCall>(ctx, 28)(ctx, q[i + 1]); }
          F<QCall>(ctx, 28)(ctx, dq);
          while (F<GetData>(ctx, 29)(ctx, dq, buf, 16, 0) != 0) { }
          long freq = Marshal.ReadInt64(buf, 0); int disj = Marshal.ReadInt32(buf, 8); if (disj != 0) continue;
          long[] ts = new long[np + 1];
          for (int i = 0; i <= np; i++) { while (F<GetData>(ctx, 29)(ctx, q[i], buf + 16, 8, 0) != 0) { } ts[i] = Marshal.ReadInt64(buf, 16); }
          for (int i = 0; i < np; i++) tot[i] += (ts[i + 1] - ts[i]) * 1000.0 / freq; good++;
        }
        for (int i = 0; i < np; i++) tot[i] /= Math.Max(good, 1);
        runs.Add(tot);
      }
      double[] sums = new double[3]; for (int r = 0; r < 3; r++) { foreach (var v in runs[r]) sums[r] += v; }
      Array.Sort(sums);
      Console.Write("BENCH ms per pass (3 runs):");
      foreach (var r in runs) { Console.Write(" |"); foreach (var v in r) Console.Write(" " + v.ToString("F3")); }
      Console.WriteLine("; median total " + sums[1].ToString("F3"));
    }
    return 0;
  }
}
