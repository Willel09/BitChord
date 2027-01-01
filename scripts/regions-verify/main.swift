// Feeds simulated downloads through the production edge detection, next to
// the once-a-second loop it replaced; the finished file is the truth. Arguments: work dir, then file@duration@download-seconds.
import Foundation
func cpu()->Double{var u=rusage();getrusage(RUSAGE_SELF,&u);return Double(u.ru_utime.tv_sec+u.ru_stime.tv_sec)+Double(u.ru_utime.tv_usec+u.ru_stime.tv_usec)/1e6}
var failures=0
func check(_ ok:Bool,_ n:String){print((ok ? "ok   ":"FAIL ")+n);if !ok{failures+=1}}
final class Box:@unchecked Sendable{var v=0;var log:[(Double,Double?,Double)]=[];var wanted=true}
let work=CommandLine.arguments[1]
/// Starts a fake download: `head` bytes at once, then the rest over `seconds`.
func download(_ src:String,_ name:String,head:Int,seconds:Double)->(String,Task<Void,Never>){
 let data=try! Data(contentsOf:URL(fileURLWithPath:src));let p=work+"/"+name
 for s in ["",".grow",".len",".complete"]{try? FileManager.default.removeItem(atPath:p+s)}
 try! data.prefix(head).write(to:URL(fileURLWithPath:p));try! Data().write(to:URL(fileURLWithPath:p+".grow"))
 try! "\(data.count)".write(toFile:p+".len",atomically:true,encoding:.utf8)
 let t=Task.detached{let h=FileHandle(forWritingAtPath:p)!;h.seekToEndOfFile();let n=max(1,Int(seconds*4));let step=(data.count-head)/n+1
  var o=head;while o<data.count{try? await Task.sleep(for:.milliseconds(250));if Task.isCancelled{return};let e=min(o+step,data.count);h.write(data[o..<e]);o=e}
  try! Data().write(to:URL(fileURLWithPath:p+".complete"))}
 return(p,t)}
@MainActor func new(_ p:String,_ dur:Double,_ b:Box,opening:Bool=false) async->Bool{
 await PlaybackRegionStore.follow(openingKnown:opening,needsWholeFile:true,path:p,duration:{dur},wanted:{b.wanted},
  detect:{b.v+=1;return await PlaybackRegionStore.shared.regions(path:p,videoId:nil,trimEdges:true,skipSegments:false)},
  apply:{b.log.append(($0.audibleStartSeconds,$0.audibleEndSeconds,Date().timeIntervalSince1970))})}
func old(_ p:String,_ b:Box) async{for _ in 0..<300{b.v+=1
  let r=await PlaybackRegionStore.shared.regions(path:p,videoId:nil,trimEdges:true,skipSegments:false);b.log.append((r.audibleStartSeconds,r.audibleEndSeconds,Date().timeIntervalSince1970))
  if PlaybackRegionStore.isComplete(p){return};try? await Task.sleep(for:.seconds(1))}}
@main struct Checks{static func main() async{
// An isolated home, so the edge cache is this run's own.
precondition(FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].path.hasPrefix(work),"cache must be isolated")
func wipe(){try? FileManager.default.removeItem(atPath:FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].path+"/BitChord/Boundaries")}
check(PlaybackRegionStore.openingArrived(bytes:200,total:1000,duration:200),"opening: 40 s of 200 s is enough")
check(!PlaybackRegionStore.openingArrived(bytes:100,total:1000,duration:200),"opening: 20 s of 200 s is not")
check(!PlaybackRegionStore.openingArrived(bytes:128*1024,total:nil,duration:0),"opening: first range without a length is not")
check(!PlaybackRegionStore.openingArrived(bytes:500,total:1000,duration:20),"opening: half of a 20 s song is not")
var totals=(0.0,0.0)
for a in CommandLine.arguments.dropFirst(2){
 let c=a.split(separator:"@");let src=String(c[0]),dur=Double(c[1])!,secs=Double(c[2])!
 var out:[(Box,Double)]=[]
 for isNew in [false,true]{wipe();let (p,t)=download(src,"s.m4a",head:128*1024,seconds:secs);let b=Box();let s=cpu()
  if isNew{_=await new(p,dur,b)}else{await old(p,b)}
  out.append((b,cpu()-s));await t.value}
 let (o,n)=(out[0],out[1]);totals.0+=o.1;totals.1+=n.1
 check(n.0.v<=2,String(format:"%.0f s download: %d -> %d detections, %.2f -> %.2f CPU-s, start %.2f end %@",secs,o.0.v,n.0.v,o.1,n.1,n.0.log.last!.0,n.0.log.last!.1.map{"\($0)"} ?? "nil"))
 wipe();let truth=await PlaybackRegionStore.shared.regions(path:src,videoId:nil,trimEdges:true,skipSegments:false)
 if o.0.log.last!.1 != truth.audibleEndSeconds{print("     (the old loop ended on \(o.0.log.last!.1.map{"\($0)"} ?? "no tail"))")}
 check(truth.audibleStartSeconds==n.0.log.last!.0&&truth.audibleEndSeconds==n.0.log.last!.1,"  final edges match the finished file; opening start old \(o.0.log[0].0) new \(n.0.log[0].0)")
}
print(String(format:"total %.2f -> %.2f CPU-s",totals.0,totals.1))
if CommandLine.arguments.count>2{ // song change
 let c=CommandLine.arguments[2].split(separator:"@");let src=String(c[0]),dur=Double(c[1])!
 wipe();let (p,t)=download(src,"c.m4a",head:2_000_000,seconds:6);let b=Box()
 let f=Task{@MainActor in await new(p,dur,b)};try? await Task.sleep(for:.seconds(2));b.wanted=false
 let done=await f.value;check(!done&&b.v==1,"song change mid-download stops after the opening")
 b.wanted=true;let again=await new(p,dur,b,opening:true);check(again&&b.v==2,"coming back runs only the whole-file detection")
 await t.value
 let whole=Box();_=await new(src,dur,whole);check(whole.v==1,"a cached song is detected once")
}
exit(failures==0 ? 0:1)
}}
