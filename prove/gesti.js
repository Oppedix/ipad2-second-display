// Ripete nella pagina dell'iPad (kPage in ipad2.m) i tocchi veri registrati in gesti.log: ogni strisciata a tre dita deve
// essere riconosciuta nella direzione giusta, senza clic o scorrimenti di troppo. Le dita simulate non bastano: non
// riproducevano due dita che arrivano nello stesso istante. Uso: node prove/gesti.js
const fs=require('fs'),vm=require('vm');
function mk(code){let now=1000,timers=[],id=1;const ctx={};const cv=()=>({style:{},getContext:()=>({drawImage(){},canvas:{width:1024,height:748,style:{}}})});const cs=[cv(),cv()];
 const meta={content:''};const document={body:{style:{},set innerHTML(v){}},getElementsByTagName:()=>cs,createElement:cv,documentElement:{clientWidth:1024,clientHeight:748},querySelector:()=>meta};
 const g={document,innerWidth:1024,innerHeight:748,console:{log(){}},Date:{now:()=>now},Math,Image:function(){},URL:{},Blob:function(){},Uint8Array,
  setTimeout:(f,ms)=>{timers.push({id:id,t:now+ms,f});return id++},clearTimeout:i=>{timers=timers.filter(x=>x.id!=i)},setInterval:(f,ms)=>{timers.push({id:id,t:now+ms,f,ms});return id++},clearInterval:i=>{timers=timers.filter(x=>x.id!=i)}};
 g.window=g;vm.createContext(g);vm.runInContext(code,g);
 return {g,adv(to){for(;;){const n=timers.filter(x=>x.t<=to).sort((a,b)=>a.t-b.t)[0];if(!n)break;now=n.t;if(n.ms)n.t+=n.ms;else timers=timers.filter(x=>x!=n);n.f()}now=to},now:()=>now,take(){return vm.runInContext('E.splice(0)',g)}}}

const src=fs.readFileSync(__dirname+'/../ipad2.m','utf8'),blk=src.slice(src.indexOf('NSString *const kPage ='),src.indexOf('static NSString *const kBlank'));
const page=blk.split('\n').slice(1).map(l=>l.match(/^\s*@?"(.*)";?\s*(\/\/.*)?$/)).filter(Boolean).map(m=>m[1].replace(/\\"/g,'"').replace(/\\\\/g,'\\')).join('');
const G=[];let cur=null;
for(const l of fs.readFileSync(__dirname+'/gesti.log','utf8').split('\n')){if(!l)continue;const p=l.trim().split(/\s+/),k=p[1],t=+p[2],T=p.slice(3).map(x=>{const[i,a,b]=x.split(':').map(Number);return{identifier:i,pageX:a,pageY:b}});
 if(!cur||(!cur.n&&k=='start')){cur={t,ev:[],n:0,max:0};G.push(cur)}cur.ev.push([k,t-cur.t,T]);cur.n=T.length;cur.max=Math.max(cur.max,T.length)}
const p=mk(page);let bad=0,three=0;
// Misure vere dopo una rotazione: iOS 9 lascia la pagina ingrandita. La misura per il Mac resta giusta e l'ingrandimento va tolto.
const meta=p.g.document.querySelector(),before=meta.content;p.adv(p.now()+1000);p.g.innerWidth=763;p.g.innerHeight=558;
if(!p.g.R().startsWith('1024x748x')||meta.content==before||!/maximum-scale=1,/.test(meta.content)){bad++;console.log('rotazione: misura sbagliata')}else console.log('rotazione: misura giusta');
p.g.innerWidth=1024;p.g.innerHeight=748;
G.forEach((g,gi)=>{const t0=p.now()+2000;p.adv(t0);p.take();const E=[];for(const[k,t,T]of g.ev){p.adv(t0+t);p.g.document['ontouch'+k]({preventDefault(){},touches:T})}p.adv(p.now()+900);E.push(...p.take());
 const kinds=E.map(e=>e[0]).join('');let ok;
 if(g.max==3){three++;const F=g.ev.filter(e=>e[2].length==3),m=v=>['pageX','pageY'].map(q=>v.reduce((s,x)=>s+x[q],0)/3),A=m(F[0][2]),Z=m(F[F.length-1][2]),dx=Z[0]-A[0],dy=Z[1]-A[1];
  ok=kinds=='pw'&&E[1][3]==(Math.abs(dx)>Math.abs(dy)?(dx<0?1:2):(dy<0?3:4))}else ok=/^(c|dm*u|r)$/.test(kinds);
 if(!ok){bad++;console.log('gesto',gi,'con',g.max,'dita:',kinds||'ignorato')}});
const wrong=bad; // solo quelli registrati
// Via Wi-Fi un dito scorre, da fermo per mezzo secondo trascina o fa il clic destro. Ogni caso: [passi [ms, x, y] o [ms] per alzare il dito, gesti attesi]
vm.runInContext('M={style:{}}',p.g);
const one=(steps)=>{const t0=p.now();for(const[t,x,y,k]of steps){p.adv(t0+t);p.g.document['ontouch'+(x===undefined?'end':k||'move')]({preventDefault(){},touches:x===undefined?[]:[{pageX:x,pageY:y}]})}};
const slide=(from,to,step)=>{const v=[];for(let i=0;i<=8;i++)v.push([from+i*20,500,400-i*step]);v.push([to]);return v};
for(const[name,steps,wait,want]of[
 ['tocco',[[0,500,400,'start'],[80]],300,/^c$/],
 ['scorrimento lento, senza inerzia',[[0,500,400,'start'],...slide(80,600,15)],900,/^s+e$/],
 ['scorrimento lanciato',[[0,500,400,'start'],...slide(80,245,15)],3000,/^s+i+e$/],
 ['fermo e poi trascina',[[0,500,400,'start'],...slide(560,900,15)],300,/^dm+u$/],
 ['fermo e alza: clic destro',[[0,500,400,'start'],[650]],300,/^r$/]]){
  one(steps);p.adv(p.now()+wait);const got=p.take().map(e=>e[0]).join('');if(!want.test(got)){bad++;console.log('un dito, '+name+': '+got)}}
one([[0,500,400,'start'],...slide(80,245,15)]);p.adv(p.now()+100);p.take();one([[0,500,400,'start'],[60]]);{const got=p.take().map(e=>e[0]).join('');if(got!='e'){bad++;console.log('un dito, fermare l\'inerzia: '+got)}}
if(!bad)console.log('un dito via Wi-Fi: scorre, trascina, clic destro, ferma: OK');
console.log('gesti veri: '+(G.length-wrong)+' su '+G.length+' riconosciuti ('+three+' a tre dita)');process.exit(bad||!three?1:0);
