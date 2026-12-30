// Collega il codice vero della pagina (J in kPage) al codice vero del Mac (Wireless), poi prova a imbrogliare: chiave
// sbagliata, messaggio alterato, messaggio ripetuto, vecchia registrazione. Ogni volta si deve chiudere. Uso: node prove/wifi.js <eseguibile>
const fs=require('fs'),vm=require('vm'),{spawn}=require('child_process');
const src=fs.readFileSync(__dirname+'/../ipad2.m','utf8'),blk=src.slice(src.indexOf('NSString *const kPage ='),src.indexOf('static NSString *const kBlank'));
const page=blk.split('\n').slice(1).map(l=>l.match(/^\s*@?"(.*)";?\s*(\/\/.*)?$/)).filter(Boolean).map(m=>m[1].replace(/\\"/g,'"').replace(/\\\\/g,'\\')).join('');
const cv=()=>({style:{},getContext:()=>({drawImage(){},canvas:{style:{}}})}),cs=[cv(),cv()];
Object.assign(globalThis,{window:globalThis,innerWidth:1024,innerHeight:748,document:{body:{style:{}},getElementsByTagName:()=>cs,documentElement:{clientWidth:1024,clientHeight:748},querySelector:()=>null}});
crypto.webkitSubtle=crypto.subtle;
const Real=WebSocket;let mangle=null,last=null;
globalThis.WebSocket=class extends Real{constructor(u){super(u);last=this;this.shut=new Promise(r=>this.addEventListener('close',()=>r(true)))}send(b){mangle?mangle(this,b,x=>super.send(x)):super.send(b)}};
vm.runInThisContext(page);
// Suono: 60 s di pezzi arrivati con ritardi da 5 a 250 ms e un orologio dell'iPad che corre di 100 ppm. Ogni pezzo deve
// partire entro 25 ms dalla sua ora, attaccato al precedente; la tabella μ-law deve restituire quello che il Mac ha messo.
function sound(){let c=0,z=1;const dado=()=>(z=z*48271%2147483647)/2147483647; // sempre gli stessi ritardi: con quelli a caso falliva una volta su dieci
 const got=[],D=0.3,N=1920;globalThis.X={get currentTime(){return Math.floor(c*44100/512)*512/44100},destination:0,
  createBuffer:(a,n)=>({d:[new Float32Array(n),new Float32Array(n)],getChannelData(i){return this.d[i]}}),createBufferSource:()=>({playbackRate:{},connect(){},start(t){got.push([t,this.playbackRate.value])}})};
 globalThis.B=new Uint8Array(N*2).fill(255);let mac=0,arrive=0,worst=0,gap=0,sent=0;
 for(let k=0;k*N/44100<60;k++){mac=k*N/44100;arrive=Math.max(arrive,mac+.005+(dado()<.05?dado()*.245:dado()*.03));c=100+arrive*1.0001;const n=got.length;A(mac,mac+D);sent++;
  if(got.length>n){const g=got[n];worst=k>50?Math.max(worst,Math.abs(g[0]-(100+(mac+D)*1.0001))):0;if(n)gap=Math.max(gap,Math.abs(g[0]-got[n-1][0]-N/44100/got[n-1][1]))}}
 const code=v=>{let s=v<0?128:0,e=7,m=0x4000;v=Math.min(Math.abs(v),32635)+132;for(;e&&!(v&m);m>>=1)e--;return~(s|e<<4|v>>e+3&15)&255};let err=0;
 for(let v=-32000;v<32001;v+=37)err=Math.max(err,Math.abs(L[code(v)]*32768-v)/(Math.abs(v)+132));
 delete globalThis.X;console.log('   scarto massimo '+(worst*1000).toFixed(0)+' ms, buchi '+(gap*1e6).toFixed(0)+' µs, pezzi '+got.length+' su '+sent+', μ-law '+(err*100).toFixed(1)+'%');return worst<.025&&gap<1e-5&&got.length==sent&&err<.04}
const mac=spawn(process.argv[2],['--check-wifi']),later=ms=>new Promise(r=>setTimeout(()=>r(false),ms));let out='';
mac.stdout.on('data',d=>out+=d);const line=async n=>{while(out.split('\n').length<n+2)await later(20);return out.split('\n')[n]};
// true se il Mac chiude la connessione entro 3 s
const refused=async(call,f)=>{mangle=f;last=null;vm.runInThisContext(call);while(!last)await later(5);const r=await Promise.race([last.shut,later(3000)]);W.quit();mangle=null;return r};
(async()=>{
  const call=await line(0),bad=call.replace(/'([0-9a-f]{64})'\)$/,(m,k)=>"'"+k.replace(/./g,c=>c=='0'?'1':'0')+"')");let ok=true;
  const say=(name,good)=>{ok=ok&&good;console.log('Wi-Fi, '+name+': '+(good?'OK':'FALLITO'))};
  say('suono in orario',sound());
  say('chiave sbagliata respinta',await refused(bad,null));
  vm.runInThisContext(call);say('messaggi fino a 300 KB interi e in ordine',await line(1)=='OK');W.quit();
  let n=0;say('messaggio alterato respinto',await refused(call,(s,b,send)=>{if(n++==1)b[b.length-1]^=1;send(b)}));
  n=0;say('messaggio ripetuto respinto',await refused(call,(s,b,send)=>{send(b);if(n++==1)send(b)}));
  // un finto Mac ripete all'iPad una connessione registrata: la pagina non deve eseguire nulla
  const tape=[];mangle=null;const Tap=WebSocket;globalThis.WebSocket=class extends Tap{constructor(u){super(u);this.addEventListener('message',e=>tape.push(e.data))}};
  vm.runInThisContext(call);while(tape.length<3)await later(50);W.quit();const heard=tape.slice();
  let ran=0,shut=0;globalThis.WebSocket=class{constructor(){this.readyState=1;setTimeout(()=>{this.onopen();heard.forEach(d=>this.onmessage({data:d}))},5)}send(){}close(){shut=1;this.onclose&&this.onclose()}};
  const ev=globalThis.eval;globalThis.eval=x=>{ran++;return ev(x)};vm.runInThisContext(call);await later(300);const got=ran||!shut;W.quit();globalThis.eval=ev;say('registrazione respinta dall\'iPad',!got);
  mac.stdin.end();process.exit(ok?0:1)})();
setTimeout(()=>{console.log('Wi-Fi: FALLITO, tempo scaduto');mac.kill();process.exit(1)},40000);
