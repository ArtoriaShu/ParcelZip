Add-Type -TypeDefinition @"
using System;using System.Runtime.InteropServices;using System.Collections.Generic;
public static class D{
 [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
 public struct DD{public int cb;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)]public string name;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)]public string str;public int flags;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)]public string id;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)]public string key;}
 [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
 public struct M{[MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)]public string n;public short a,b,c,d;public int f;public int x,y,o,fo;public short cl,du,yr,tt,co;[MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)]public string fn;public short lp;public int bpp,w,h,fl,fr;public int i1,i2,i3,i4,i5,i6,i7,i8;}
 [DllImport("user32.dll",CharSet=CharSet.Unicode)]static extern bool EnumDisplaySettingsW(string d,int m,ref M dm);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)]static extern bool EnumDisplayDevicesW(string d,uint i,ref DD dd,uint f);
 public static string Run(){
  var sb=new System.Text.StringBuilder();
  for(uint j=0;;j++){var dd=new DD();dd.cb=Marshal.SizeOf(typeof(DD));if(!EnumDisplayDevicesW(null,j,ref dd,0))break;
   sb.AppendLine("dev "+j+" "+dd.name+" ["+dd.str+"] flags="+dd.flags);
   if((dd.flags&1)==0)continue;
   var m=new M();m.c=(short)Marshal.SizeOf(typeof(M));EnumDisplaySettingsW(dd.name,-1,ref m);sb.AppendLine("  current "+m.w+"x"+m.h+"@"+m.fr);
   var s=new SortedSet<string>();for(int i=0;EnumDisplaySettingsW(dd.name,i,ref m);i++)s.Add(m.w+"x"+m.h);
   sb.AppendLine("  modes "+string.Join(" ",s));}
  return sb.ToString();}
}
"@
[D]::Run()
