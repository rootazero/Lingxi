#Requires -Version 7
# Child of the instrumented test host only. No title search, focus changes or key replay.
param([string]$Root, [string]$RunId, [int]$Owner)
$ErrorActionPreference = 'Stop'
if (!('PreviewInput' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Diagnostics;
public static class PreviewInput {
    [StructLayout(LayoutKind.Sequential)]
    struct Gui { public int size,flags; public IntPtr active,focus,capture,menu,move,caret; public int l,t,r,b; }
    // The test VM is x64. INPUT has a 32-byte union at byte 8.
    [StructLayout(LayoutKind.Explicit, Size=40)]
    struct Input {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public ushort vk;
        [FieldOffset(10)] public ushort scan;
        [FieldOffset(12)] public uint flags;
        [FieldOffset(24)] public UIntPtr tag;
    }
    [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int pid);
    [DllImport("user32")] static extern bool GetGUIThreadInfo(uint thread,ref Gui gui);
    [DllImport("user32")] static extern IntPtr OpenInputDesktop(int flags,bool inherit,int access);
    [DllImport("user32")] static extern bool CloseDesktop(IntPtr handle);
    [DllImport("user32",EntryPoint="GetUserObjectInformationA",ExactSpelling=true)] static extern bool GetUserObjectInformation(IntPtr h,int index,byte[] buffer,int length,out int size);
    [DllImport("user32")] public static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern short VkKeyScanEx(char letter,IntPtr layout);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern uint MapVirtualKeyEx(uint code,uint mode,IntPtr layout);
    public static bool SampleLayout(IntPtr layout) {
        long id=layout.ToInt64();
        if(id!=0x04090409 && id!=0x08040804) return false;
        foreach(char ch in "nihaov0129 ") {
            if(VkKeyScanEx(ch,layout)!=char.ToUpperInvariant(ch)) return false;
        }
        return VkKeyScanEx('/',layout)==191 && MapVirtualKeyEx(53,1,layout)==191;
    }
    public static long Layout(long window,int owner) {
        uint tid=GetWindowThreadProcessId(new IntPtr(window),out int pid);
        return tid!=0 && pid==owner ? GetKeyboardLayout(tid).ToInt64() : 0;
    }
    [DllImport("user32")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32")] static extern short GetKeyState(int vk);
    [DllImport("user32")] static extern uint SendInput(uint count,Input[] input,int size);
    [DllImport("wtsapi32")] static extern bool WTSQuerySessionInformation(IntPtr server,int session,int info,out IntPtr p,out int bytes);
    [DllImport("wtsapi32")] static extern void WTSFreeMemory(IntPtr p);
    public static bool Active() {
        int session=Process.GetCurrentProcess().SessionId;
        IntPtr state;
        int bytes;
        if (IntPtr.Size!=8 || session==0 || !WTSQuerySessionInformation(IntPtr.Zero,session,8,out state,out bytes)) return false;
        try { if (bytes!=4 || Marshal.ReadInt32(state)!=0) return false; } finally { WTSFreeMemory(state); }
        IntPtr d=OpenInputDesktop(0,false,1);
        if (d==IntPtr.Zero) return false;
        try {
            byte[] name=new byte[256];
            return GetUserObjectInformation(d,2,name,name.Length,out bytes) && bytes>0 &&
                String.Equals(System.Text.Encoding.ASCII.GetString(name,0,bytes-1),"Default",StringComparison.OrdinalIgnoreCase);
        } finally { CloseDesktop(d); }
    }
    public static bool Focused(long window,int owner,long layout) {
        var h=new IntPtr(window);
        int pid;
        if(h==IntPtr.Zero || h!=GetForegroundWindow()) return false;
        uint tid=GetWindowThreadProcessId(h,out pid);
        var g=new Gui{size=Marshal.SizeOf<Gui>()};
        if(tid==0 || pid!=owner || !GetGUIThreadInfo(tid,ref g) || g.active!=h || g.focus!=h || (g.flags & ~1)!=0) return false;
        // Verify the actual sample mapping. IME interception must still fail the message assertions.
        if(!SampleLayout(new IntPtr(layout)) || GetKeyboardLayout(tid).ToInt64()!=layout || (GetKeyState(20)&1)!=0) return false;
        foreach(int key in new[]{16,17,18,91,92}) if(GetAsyncKeyState(key)<0) return false;
        return true;
    }
    public static int CheckBatch(int[] events) {
        var down = new System.Collections.Generic.HashSet<int>();
        foreach(int k in events) {
            if(k==0 || Math.Abs(k)>255) throw new Exception("invalid VK");
            if(k>0) down.Add(k); else if(!down.Remove(-k)) throw new Exception("unreleased key");
        }
        if(down.Count!=0 || events.Length<2 || events[events.Length-1]>=0) throw new Exception("unreleased key");
        return events.Length;
    }
    public static int Deliver(long window,int pid,int[] events,long seq,long layout) {
        var inputs=new Input[CheckBatch(events)];
        for(int i=0;i<inputs.Length;i++) {
            int vk=Math.Abs(events[i]);
            inputs[i]=new Input {type=1,vk=(ushort)(vk==191?0:vk),scan=(ushort)(vk==191?53:0),
                flags=(uint)((events[i]<0?2:0) | (vk==191?8:0) | ((vk==37 || vk==39)?1:0)), tag=(UIntPtr)seq};
        }
        if(!Active() || !Focused(window,pid,layout)) throw new Exception("lost target");
        int sent=(int)SendInput((uint)inputs.Length,inputs,40);
        if(!Active() || !Focused(window,pid,layout)) throw new Exception("target changed during dispatch");
        return sent;
    }
}
'@
}

function Assert-InteractiveDesktop {
    if (![PreviewInput]::Active()) { throw 'inactive or locked test desktop' }
}

function Invoke-CheckedKey($Driver, $Now, $Key, [scriptblock]$Send) {
    if ($Driver.Stopped) { throw 'stopped' }
    $Driver.Stopped = $true
    foreach ($field in 'Process','Created','Window','Session','Capture','Layout','Active','Focus','Safe') {
        if (!$Now[$field] -or $Now[$field] -ne $Driver.Target[$field]) { throw "invalid target $field" }
    }
    $keys = @{n=78;i=73;h=72;a=65;o=79;v=86;space=32;tab=9;left=37;right=39;'1'=49;'2'=50;'9'=57;'0'=48}
    if ($Key -ceq 'lookup') { $batch = @(17,191,-191,-17) }
    elseif ($Key -ceq 'repeat') { $batch = @(78,78,-78) }
    elseif ($Key -ceq 'burst') { $batch = @(78,-78,73,-73,72,-72,65,-65,79,-79) }
    elseif ($keys.ContainsKey($Key)) { $vk = $keys[$Key]; $batch = @($vk,(-$vk)) }
    else { throw 'unknown key' }
    if ((& $Send $batch) -ne $batch.Count) { throw 'partial SendInput' }
    $Driver.Stopped = $false
}

function Assert-History($First, $Reopened, $Remaining) {
    foreach ($records in @($First,$Reopened)) {
        if ($records.Count -ne 1 -or $records[0] -cne '你好') { throw 'invalid history' }
    }
    if ($Remaining -ne 0) { throw 'history not cleared' }
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'elevated' }
. "$PSScriptRoot/foreground.ps1" -Root $Root -RunId $RunId
Assert-RunRoot $Root $RunId
if ($env:LX_PREVIEW_TOKEN -cnotmatch '^[a-f0-9]{32}$' -or
    !(Test-Path -LiteralPath "$Root\nsh\desktop\Foreground-$env:LX_PREVIEW_TOKEN.test.tsx")) { throw 'wrong fixture' }
Assert-InteractiveDesktop
$parent = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
if ($parent -ne $Owner -or $env:LX_PREVIEW_RUN -cne $RunId) { throw 'wrong parent' }
$hostProcess = Get-Process -Id $Owner
$exe = "$Root\build\debug\nsh-app-lingxi-desktop-windows-host.exe"
Assert-RunPath $Root $exe
$created = $hostProcess.StartTime.ToFileTimeUtc()
if ($hostProcess.Path -ne $exe -or $hostProcess.SessionId -ne (Get-Process -Id $PID).SessionId) { throw 'wrong host' }
$sequence = 0
$driver = $null
[Console]::WriteLine('ready')
while ($null -ne ($line = [Console]::ReadLine())) {
    if ($line -cnotmatch '^([1-9]\d*) ([1-9]\d*) ([1-9]\d*) ([a-z0129]+)$') { throw 'malformed request' }
    $seq,$window,$capture,$key = [long]$Matches[1],[long]$Matches[2],[long]$Matches[3],$Matches[4]
    $sequence++
    if ($seq -ne $sequence -or $hostProcess.HasExited) { throw 'stale sequence' }
    $live = Get-Process -Id $Owner
    $layout = [PreviewInput]::Layout($window,$Owner)
    $state = @{Layout=$layout; Process=$live.Id; Created=$live.StartTime.ToFileTimeUtc(); Window=$window; Capture=$capture
        Session=$live.SessionId; Active=[PreviewInput]::Active(); Focus=[PreviewInput]::Focused($window,$Owner,$layout)
        Safe=($live.Path -eq $exe -and $created -eq $live.StartTime.ToFileTimeUtc())}
    if (!$driver) { $driver = @{Target=$state;Stopped=$false} }
    Invoke-CheckedKey $driver $state $key { param($events) [PreviewInput]::Deliver($window,$Owner,$events,$seq,$layout) }
    [Console]::WriteLine("sent $seq")
}
