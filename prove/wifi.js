// Collega il codice vero della pagina (J in kPage) al codice vero del Mac (Wireless), poi prova a imbrogliare: chiave
// sbagliata, messaggio alterato, messaggio ripetuto. Il Mac deve chiudere ogni volta. Uso: node prove/wifi.js <eseguibile>
const fs=require('fs'),vm=require('vm'),{spawn}=require('child_process');
const src=fs.readFileSync(__dirname+'/../ipad2.m','utf8'),blk=src.slice(src.indexOf('NSString *const kPage ='),src.indexOf('static NSString *const kBlank'));
const page=blk.split('\n').slice(1).map(l=>l.match(/^\s*@?"(.*)";?\s*(\/\/.*)?$/)).filter(Boolean).map(m=>m[1].replace(/\\"/g,'"').replace(/\\\\/g,'\\')).join('');
const cv=()=>({style:{},getContext:()=>({drawImage(){},canvas:{style:{}}})}),cs=[cv(),cv()];
Object.assign(globalThis,{window:globalThis,innerWidth:1024,innerHeight:748,document:{body:{style:{}},getElementsByTagName:()=>cs}});
crypto.webkitSubtle=crypto.subtle;
const Real=WebSocket;let mangle=null,last=null;
globalThis.WebSocket=class extends Real{constructor(u){super(u);last=this;this.shut=new Promise(r=>this.addEventListener('close',()=>r(true)))}send(b){mangle?mangle(this,b,x=>super.send(x)):super.send(b)}};
vm.runInThisContext(page);
const mac=spawn(process.argv[2],['--check-wifi']),later=ms=>new Promise(r=>setTimeout(()=>r(false),ms));let out='';
mac.stdout.on('data',d=>out+=d);const line=async n=>{while(out.split('\n').length<n+2)await later(20);return out.split('\n')[n]};
// true se il Mac chiude la connessione entro 3 s
const refused=async(call,f)=>{mangle=f;last=null;vm.runInThisContext(call);while(!last)await later(5);const r=await Promise.race([last.shut,later(3000)]);W.quit();mangle=null;return r};
(async()=>{
  const call=await line(0),bad=call.replace(/'([0-9a-f]{64})'\)$/,(m,k)=>"'"+k.replace(/./g,c=>c=='0'?'1':'0')+"')");let ok=true;
  const say=(name,good)=>{ok=ok&&good;console.log('Wi-Fi, '+name+': '+(good?'OK':'FALLITO'))};
  say('chiave sbagliata respinta',await refused(bad,null));
  vm.runInThisContext(call);say('messaggi fino a 300 KB interi e in ordine',await line(1)=='OK');W.quit();
  let n=0;say('messaggio alterato respinto',await refused(call,(s,b,send)=>{if(n++==1)b[b.length-1]^=1;send(b)}));
  n=0;say('messaggio ripetuto respinto',await refused(call,(s,b,send)=>{send(b);if(n++==1)send(b)}));
  mac.stdin.end();process.exit(ok?0:1)})();
setTimeout(()=>{console.log('Wi-Fi: FALLITO, tempo scaduto');mac.kill();process.exit(1)},40000);
