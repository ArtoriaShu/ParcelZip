/* Liquid Glass UI (https://github.com/bilalgursen/liquid-glass) & Distortion Waves (Jakub Antalik) — MIT License. See ./LICENSE */
var Rr=Object.defineProperty;var cn=(t,e,n)=>()=>{if(n)throw n[0];try{return t&&(e=t(t=0)),e}catch(o){throw n=[o],o}};var kr=(t,e)=>{for(var n in e)Rr(t,n,{get:e[n],enumerable:!0})};function $t(t,e){let n=[],o=0,a=0;for(let s=0;s<t.length;s++){let h=t[s];h==="("?o++:h===")"?o--:h===e&&o===0&&(n.push(t.slice(a,s)),a=s+1)}return n.push(t.slice(a)),n.map(s=>s.trim()).filter(Boolean)}function dn(t,e){if(!t)return e/2;let n=/^calc\(([-\d.]+)% ([+-]) ([\d.]+)px\)$/.exec(t);return n?e*Number(n[1])/100+(n[2]==="-"?-1:1)*Number(n[3]):/^-?[\d.]/.test(t)?Rn(t,e):t==="left"||t==="top"?0:t==="right"||t==="bottom"?e:e/2}function aa(t,e,n){let[o,a,s,h]=$t(t," ");return h?[o==="right"?e-dn(a,e):dn(a,e),s==="bottom"?n-dn(h,n):dn(h,n)]:((o==="top"||o==="bottom"||a==="left"||a==="right")&&([o,a]=[a,o]),[dn(o,e),dn(a,n)])}function fn(t,e=""){let n=La.get(t);if(n&&n.key===e)return n.ok;let o=!1;try{let a=document.createElement("canvas");a.width=a.height=1;let s=a.getContext("2d",{willReadFrequently:!0});s&&(s.drawImage(t,0,0,1,1),s.getImageData(0,0,1,1),o=!0)}catch{}return La.set(t,{key:e,ok:o}),o}function ra(t,e){if(t.complete)return t.naturalWidth>0;if(!e)return!1;let n=ta.get(t);if(!n){let o=n=new Set;ta.set(t,o),t.addEventListener("load",()=>{ta.delete(t),o.forEach(a=>a())},{once:!0})}return n.add(e),!1}function _a(t){let e=_n.get(t);return e||(_n.size>200&&_n.clear(),e=new Image,Cr(t)||(e.crossOrigin="anonymous"),e.decoding="async",e.src=t,_n.set(t,e)),e}function Aa(t,e,n,o,a,s,h){let u=h.objectFit,l=a.w,c=a.h;if(u!=="fill"){let S=Math.min(a.w/n,a.h/o),R=u==="cover"?Math.max(a.w/n,a.h/o):u==="none"?1:u==="scale-down"?Math.min(1,S):S;l=n*R,c=o*R}let[p,f]=aa(h.objectPosition,a.w-l,a.h-c),M=s>0||l>a.w+.5||c>a.h+.5;M&&(t.save(),t.beginPath(),t.roundRect(a.x,a.y,a.w,a.h,s),t.clip()),t.drawImage(e,a.x+p,a.y+f,l,c),M&&t.restore()}function Lr(t,e,n,o,a,s){if(Fa)return;let h=`${n}|${s}|${Math.round(o.w)}x${Math.round(o.h)}`,u=Pa.get(e);if(!u||u.key!==h){let l=e.cloneNode(!0),c=[e,...e.querySelectorAll("*")],p=[l,...l.querySelectorAll("*")];c.forEach((M,S)=>{let R=getComputedStyle(M),L=p[S];L.removeAttribute("class"),L.style.fill=R.fill,L.style.stroke=R.stroke,L.style.animation="none"}),l.setAttribute("xmlns","http://www.w3.org/2000/svg"),l.setAttribute("width",String(o.w)),l.setAttribute("height",String(o.h)),l.style.color=n;let f=new Image;f.src=`data:image/svg+xml;charset=utf-8,${encodeURIComponent(new XMLSerializer().serializeToString(l))}`,u={key:h,image:f},Pa.set(e,u)}ra(u.image,a)&&(fn(u.image)?t.drawImage(u.image,o.x,o.y,o.w,o.h):Fa=!0)}function Ba(t,e){let n=[];for(let o of t){let a=$t(o," "),s=[];for(;a.length&&/^-?[\d.]+(%|px)$/.test(a[a.length-1]);)s.unshift(a.pop());if(!a.length)continue;let h=a.join(" ").replace(/currentcolor/gi,e);s.length||n.push({color:h,at:null,px:!1});for(let u of s)n.push({color:h,at:parseFloat(u),px:u.endsWith("px")})}return n.length>1?n:null}function Ar(t,e){let n=/^url\((['"]?)(.*)\1\)$/.exec(t);if(n)return{kind:"url",src:n[2]};let o=/^(repeating-)?(linear|radial)-gradient\(([\s\S]*)\)$/.exec(t);if(!o)return null;let a=!!o[1],s=$t(o[3],","),h=s[0]??"",u=h.replace(/\bin\s+[\w-]+(\s+\w+\s+hue)?/i,"").trim(),l=u===""&&h!=="";if(o[2]==="linear"){let R=Math.PI,L="",G=l;if(/^to\s/.test(u)){let E=/top/.test(u)?"t":/bottom/.test(u)?"b":"",y=/left/.test(u)?"l":/right/.test(u)?"r":"";E&&y?L=E+y:R={t:0,r:Math.PI/2,b:Math.PI,l:Math.PI*1.5}[E||y]??Math.PI,G=!0}else if(/^-?[\d.]+(deg|grad|rad|turn)$/.test(u)){let E=parseFloat(u);R=u.endsWith("turn")?E*Math.PI*2:u.endsWith("grad")?E*Math.PI/200:u.endsWith("rad")?E:E*Math.PI/180,G=!0}let B=Ba(G?s.slice(1):s,e);return B&&{kind:"linear",repeating:a,stops:B,angle:R,corner:L}}let c=l||/^(circle|ellipse|closest-|farthest-|at\s|-?[\d.]+(px|%))/.test(u),[p="",f="center"]=c?u.split(/\s*\bat\s+/):[],M=p.match(/-?[\d.]+(px|%)/g)??[],S=Ba(c?s.slice(1):s,e);return S&&{kind:"radial",repeating:a,stops:S,circle:/circle/.test(p)||M.length===1,extent:/(closest|farthest)-(side|corner)/.exec(p)?.[0]??"farthest-corner",size:M,at:f}}function Pr(t){let e=t.backgroundImage,n=/currentcolor/i.test(e)?`${e}|${t.color}`:e,o=In.get(n);return o||(In.size>300&&In.clear(),o=$t(e,",").map(a=>Ar(a,t.color)),In.set(n,o)),o}function Da(t){let e=/^rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)/.exec(t);if(e)return`rgba(${e[1]}, ${e[2]}, ${e[3]}, 0)`;let n=/^([a-z-]+\([^/)]+?)\s*(\/[^)]*)?\)$/.exec(t);return n?`${n[1]} / 0)`:t}function Ga(t,e,n,o=1){let a=t.map(p=>p.at===null?null:p.px?p.at/Math.max(e,1e-6):p.at/100);a[0]===null&&(a[0]=0),a[a.length-1]===null&&(a[a.length-1]=1);for(let p=1;p<a.length;p++){if(a[p]===null){let f=p;for(;a[f]===null;)f++;let M=a[p-1],S=Math.max(a[f],M);for(let R=p;R<f;R++)a[R]=M+(S-M)*(R-p+1)/(f-p+1)}a[p]=Math.max(a[p],a[p-1])}let s=[];t.forEach((p,f)=>{let M=a[f],S=t[f-1],R=t[f+1],L=!Tn(p.color),G=L&&!!S&&Tn(S.color),B=L&&!!R&&Tn(R.color);G&&s.push([M,Da(S.color)]),B&&s.push([M,Da(R.color)]),!G&&!B&&s.push([M,p.color])});let h=s[0][0],u=s[s.length-1][0],l=u-h;if(n&&l>1e-4){let p=Math.floor(-h/l),f=Math.ceil((o-h)/l)-p;if(f>200)return null;let M=s;s=[];for(let S=p;S<p+f;S++)for(let[R,L]of M)s.push([R+S*l,L]);h+=p*l,u=h+f*l}let c=Math.max(u-h,.02/Math.max(e,1e-6));return{from:h,to:h+c,stops:s.map(([p,f])=>[Math.min(1,Math.max(0,(p-h)/c)),f])}}function Fr(t,e,n,o){if(e.kind==="linear"){let R=e.angle;if(e.corner){let F=Math.atan2(o,n);R={tr:F,br:Math.PI-F,bl:Math.PI+F,tl:-F}[e.corner]??F}let L=Math.sin(R),G=Math.cos(R),B=Math.abs(n*L)+Math.abs(o*G),E=Ga(e.stops,B,e.repeating);if(!E)return;let y=F=>n/2+L*B*(F-.5),T=F=>o/2-G*B*(F-.5),m=t.createLinearGradient(y(E.from),T(E.from),y(E.to),T(E.to));for(let[F,U]of E.stops)m.addColorStop(F,U);t.fillStyle=m,t.fillRect(0,0,n,o);return}let[a,s]=aa(e.at,n,o),h=[Math.abs(a),Math.abs(n-a)],u=[Math.abs(s),Math.abs(o-s)],l=e.extent.startsWith("closest")?Math.min:Math.max,c=l(...h),p=l(...u);if(e.size.length?(c=Rn(e.size[0],n),p=e.size[1]?Rn(e.size[1],o):c):e.circle?c=p=e.extent.endsWith("corner")?Math.hypot(c,p):l(c,p):e.extent.endsWith("corner")&&(c*=Math.SQRT2,p*=Math.SQRT2),c<.01||p<.01)return;let f=Ga(e.stops,c,e.repeating,Math.hypot(Math.max(...h)/c,Math.max(...u)/p));if(!f)return;let M=Math.max(0,c*f.from),S=t.createRadialGradient(0,0,M,0,0,Math.max(c*f.to,M+.001));for(let[R,L]of f.stops)S.addColorStop(R,L);t.save(),t.translate(a,s),t.scale(1,p/c),t.fillStyle=S,t.fillRect(-a,-s*c/p,n,o*c/p),t.restore()}function Br(t,e,n,o,a){let s=Pr(e),h=$t(e.backgroundSize,","),u=$t(e.backgroundPosition,","),l=$t(e.backgroundRepeat,",");for(let c=s.length-1;c>=0;c--){let p=s[c];if(!p)continue;let f=null,M=n.w,S=n.h;if(p.kind==="url"){if(f=_a(p.src),!ra(f,a)||!fn(f))continue;M=f.naturalWidth,S=f.naturalHeight}let R=h[c%h.length]??"auto";if(R==="cover"||R==="contain"){let _=(R==="cover"?Math.max:Math.min)(n.w/M,n.h/S);M*=_,S*=_}else{let[_="auto",K="auto"]=$t(R," "),he=M/S;_!=="auto"&&(M=Rn(_,n.w)),K!=="auto"&&(S=Rn(K,n.h)),f&&_!=="auto"&&K==="auto"&&(S=M/he),f&&_==="auto"&&K!=="auto"&&(M=S*he)}if(!(M>=.5&&S>=.5))continue;let[L,G]=aa(u[c%u.length]??"0% 0%",n.w-M,n.h-S),B=l[c%l.length]??"repeat",[E,y=E]=B.split(" "),T=B!=="repeat-y"&&E!=="no-repeat",m=B!=="repeat-x"&&y!=="no-repeat",F=n.x+L,U=n.y+G,O=T?Math.floor((o.x-F)/M):0,q=T?Math.floor((o.x+o.w-F-.01)/M):0,ee=m?Math.floor((o.y-U)/S):0,ue=m?Math.floor((o.y+o.h-U-.01)/S):0;if(!((q-O+1)*(ue-ee+1)>400))try{for(let _=ee;_<=ue;_++)for(let K=O;K<=q;K++)t.save(),t.translate(F+K*M,U+_*S),f?t.drawImage(f,0,0,M,S):Fr(t,p,M,S),t.restore()}catch{t.restore()}}}function Dr(t,e,n,o,a,s,h,u){let l=e.textContent??"",c=l.replace(/\s+/g," ").trim();if(!c)return;u.selectNodeContents(e);let p=[...u.getClientRects()].filter(y=>y.width>.5);if(!p.some(h))return;let f=n.textTransform;f==="uppercase"?c=c.toLocaleUpperCase(s):f==="lowercase"?c=c.toLocaleLowerCase(s):f==="capitalize"&&(c=c.replace(/(^|\s)(\S)/g,(y,T,m)=>T+m.toUpperCase()));let M=n.direction==="rtl";t.font=`${n.fontStyle} ${n.fontWeight} ${n.fontSize} ${n.fontFamily}`,"letterSpacing"in t&&(t.letterSpacing=n.letterSpacing==="normal"?"0px":n.letterSpacing),t.direction=M?"rtl":"ltr",t.textAlign="left",t.fillStyle=n.color,t.textBaseline="alphabetic";let S=t.measureText("Hg\u0130\u015F"),R=S.fontBoundingBoxAscent,L=S.fontBoundingBoxDescent,G=t.measureText(" ").width,B=c.split(" "),E=0;p.forEach((y,T)=>{let m="";if(T===p.length-1)m=B.slice(E).join(" ");else for(;E<B.length;){let O=m?`${m} ${B[E]}`:B[E];if(m&&t.measureText(O).width>y.width+1)break;m=O,E++}if(!m||!h(y))return;let F=T===0&&!M&&/^\s/.test(l)&&y.width-t.measureText(m).width>G*.5?G:0,U=y.top-a+(y.height-(R+L))/2+R;t.fillText(m,y.left-o+F,U)})}function Gr(t,e,n,o){let a=t.getTransform(),s=a.a,h=a.d,u=Math.max(0,Math.floor(e.x*s+a.e)),l=Math.max(0,Math.floor(e.y*h+a.f)),c=Math.min(t.canvas.width,Math.ceil((e.x+e.w)*s+a.e))-u,p=Math.min(t.canvas.height,Math.ceil((e.y+e.h)*h+a.f))-l;if(c<1||p<1)return;let f=Math.ceil(o*s*3);Nt??=document.createElement("canvas"),Nt.width=c+2*f,Nt.height=p+2*f;let M=Nt.getContext("2d");M&&(M.imageSmoothingEnabled=!1,M.drawImage(t.canvas,u,l,c,p,f,f,c,p),M.drawImage(Nt,f,f,1,p,0,f,f,p),M.drawImage(Nt,f+c-1,f,1,p,f+c,f,f,p),M.drawImage(Nt,0,f,c+2*f,1,0,0,c+2*f,f),M.drawImage(Nt,0,f+p-1,c+2*f,1,0,f+p,c+2*f,f),t.save(),t.beginPath(),t.roundRect(e.x,e.y,e.w,e.h,n),t.clip(),t.setTransform(1,0,0,1,0,0),t.globalAlpha=1,t.clearRect(u,l,c,p),t.filter=`blur(${o*s}px)`,t.drawImage(Nt,u-f,l-f),t.restore())}function zr(t,e){let n=t.position!=="static",o=(n||e)&&t.zIndex!=="auto"&&parseInt(t.zIndex,10)||0;return o?[o<0?0:3,o]:[n||t.opacity!=="1"||t.transform!=="none"||t.filter!=="none"||t.isolation==="isolate"||(t.backdropFilter||"none")!=="none"?2:1,0]}function _r(t,e){if(!t||t==="none")return null;let n=/^path\((?:[a-z-]+\s*,\s*)?["'](.*)["']\)$/s.exec(t);if(n){let L=new Path2D;return L.addPath(new Path2D(n[1]),new DOMMatrix().translate(e.x,e.y)),L}let o=/^inset\((.*)\)$/s.exec(t);if(!o)return null;let[a,s=""]=o[1].split(/\s+round\s+/),h=(L,G)=>L.endsWith("%")?parseFloat(L)/100*G:parseFloat(L)||0,u=a.trim().split(/\s+/),l=h(u[0],e.h),c=h(u[1]??u[0],e.w),p=h(u[2]??u[0],e.h),f=h(u[3]??u[1]??u[0],e.w),M=Math.max(0,e.w-f-c),S=Math.max(0,e.h-l-p),R=new Path2D;return R.roundRect(e.x+f,e.y+l,M,S,Math.min(s?h(s.trim().split(/\s+/)[0],Math.min(M,S)):0,M/2,S/2)),R}function Ur(t){if(na?.of===t)return na.is;let e;try{e=Intl.getCanonicalLocales(t)[0]}catch{}return na={of:t,is:e},e}function Zt(t,e,n){let{origin:o,region:a,pinnedIn:s,skip:h,onStale:u,cacheKey:l=document.documentElement.className,found:c}=n,p=o.left,f=o.top,M=[],S=E=>!a||E.right>a.left&&E.left<a.right&&E.bottom>a.top&&E.top<a.bottom,R=Ur(document.documentElement.lang),L=document.createRange(),G=(E,y,T=!1,m=getComputedStyle(E),F)=>{if(h?.(E)||m.display==="none"||m.visibility==="hidden")return;let U=y*Number(m.opacity);if(U<.01)return;if(!T&&E!==e&&(m.position==="fixed"||m.position==="sticky")){M.push({element:E,opacity:y}),c?.pinned.push(E);return}let O=()=>{let _=/flex|grid/.test(m.display),K=[];if(m.contentVisibility==="hidden")return;let he=E instanceof HTMLDetailsElement&&!E.open?E.querySelector(":scope > summary"):void 0;for(let Z of E.childNodes){if(he!==void 0&&Z!==he)continue;if(!(Z instanceof Element)){K.push({node:Z,childStyle:null,layer:1,z:0});continue}let H=getComputedStyle(Z),ce;if(H.position!=="fixed"&&H.position!=="sticky"&&H.display!=="contents"&&(ce=Z.getBoundingClientRect(),za(ce)||!S(ce)))continue;let[be,X]=zr(H,_);K.push({node:Z,childStyle:H,layer:be,z:X,rect:ce})}K.sort((Z,H)=>Z.layer-H.layer||Z.z-H.z);for(let{node:Z,childStyle:H,rect:ce}of K)H?G(Z,U,!1,H,ce):Z.nodeType===Node.TEXT_NODE&&(t.globalAlpha=U,Dr(t,Z,m,p,f,R,S,L))};if(m.display==="contents"){O();return}let q=F??E.getBoundingClientRect();if(za(q)||!S(q))return;if(c){if(T)c.touched=!0;else if(!c.loose){let _=E.style;c.loose=m.animationName!=="none"||m.backgroundImage!=="none"&&m.backgroundAttachment.includes("fixed")||!!_&&!!(_.transform||_.translate||_.rotate||_.scale)}}let ee={x:q.left-p,y:q.top-f,w:q.width,h:q.height},ue=_r(m.clipPath,ee);ue&&(t.save(),t.clip(ue));try{B(E,m,q,ee,U,O)}finally{ue&&t.restore()}},B=(E,y,T,m,F,U)=>{let O=Math.min(parseFloat(y.borderTopLeftRadius)||0,T.width/2,T.height/2),q=/blur\(([\d.]+)px\)/.exec(y.backdropFilter);q&&Gr(t,m,O,Number(q[1])),t.globalAlpha=F;let ee=y.backgroundClip!=="text";if(ee&&Tn(y.backgroundColor)&&(t.beginPath(),t.roundRect(m.x,m.y,m.w,m.h,O),t.fillStyle=y.backgroundColor,t.fill()),ee&&y.backgroundImage!=="none"){let _={...m};a&&(_.x=Math.max(m.x,a.left-p),_.y=Math.max(m.y,a.top-f),_.w=Math.min(m.x+m.w,a.right-p)-_.x,_.h=Math.min(m.y+m.h,a.bottom-f)-_.y);let K=y.backgroundAttachment.includes("fixed")?{x:-p,y:-f,w:innerWidth,h:innerHeight}:m;t.save(),t.beginPath(),t.roundRect(m.x,m.y,m.w,m.h,O),t.clip(),Br(t,y,K,_,u),t.restore()}if(y.borderWidth!=="0px"){let _=Ir.map(re=>({width:parseFloat(y[`border${re}Width`])||0,line:y[`border${re}Style`],color:y[`border${re}Color`]})),[K,he,Z,H]=_.map(re=>re.width),ce=_.every(re=>re.width===K&&re.line===_[0].line&&re.color===_[0].color),be=[[m.x,m.y],[m.x+m.w,m.y],[m.x+m.w,m.y+m.h],[m.x,m.y+m.h]],X=[[m.x+H,m.y+K],[m.x+m.w-he,m.y+K],[m.x+m.w-he,m.y+m.h-Z],[m.x+H,m.y+m.h-Z]];_.forEach(({width:re,line:me,color:ze},I)=>{if(!(!(re>0)||me==="none"||!Tn(ze)||ce&&I>0)){if(t.save(),t.beginPath(),ce)t.roundRect(m.x+re/2,m.y+re/2,m.w-re,m.h-re,Math.max(0,O-re/2));else{let[oe,pe,w,le]=[be[I],be[(I+1)%4],X[(I+1)%4],X[I]];O>0&&(t.roundRect(m.x,m.y,m.w,m.h,O),t.clip(),t.beginPath());for(let[_e,ie]of[hn(oe,le),hn(pe,w),hn(w,pe),hn(le,oe)])t.lineTo(_e,ie);t.clip(),t.beginPath();let j=[(oe[0]+le[0])/2,(oe[1]+le[1])/2],se=[(pe[0]+w[0])/2,(pe[1]+w[1])/2];t.moveTo(...hn(j,se)),t.lineTo(...hn(se,j))}t.lineWidth=re,t.strokeStyle=ze,t.setLineDash(me==="dashed"?[4,3]:[]),t.stroke(),t.restore()}})}if(E instanceof SVGSVGElement){Lr(t,E,y.color,m,u,l);return}if(E instanceof HTMLCanvasElement){E.width&&E.height&&fn(E)&&t.drawImage(E,m.x,m.y,m.w,m.h);return}if(E instanceof HTMLImageElement){let _=E.currentSrc||E.src;if(!_)return;let K=E.complete&&E.naturalWidth&&fn(E,_)?E:_a(_);ra(K,u)&&fn(K,_)&&Aa(t,K,K.naturalWidth,K.naturalHeight,m,O,y);return}if(E instanceof HTMLVideoElement){E.readyState>=2&&E.videoWidth&&fn(E,E.currentSrc)&&Aa(t,E,E.videoWidth,E.videoHeight,m,O,y);return}let ue=E!==e&&y.overflow!=="visible"&&E!==document.body&&E!==document.documentElement;ue&&(t.save(),t.beginPath(),t.roundRect(m.x,m.y,m.w,m.h,O),t.clip()),U(),ue&&t.restore()};G(e,1);for(let E=0;E<M.length;E++){if(s){let y=M[E].element.getBoundingClientRect();if(!(y.right>s.left&&y.left<s.right&&y.bottom>s.top&&y.top<s.bottom))continue}G(M[E].element,M[E].opacity,!0)}t.globalAlpha=1}function Ia(t,e,n,o,a){Zt(t,e,{...a,origin:n,region:{left:n.left-o,top:n.top-o,right:n.left+n.width+o,bottom:n.top+n.height+o}})}var Tn,Rn,La,ta,Cr,_n,Pa,Fa,In,Nt,Ir,hn,za,na,Un=cn(()=>{Tn=t=>!!t&&t!=="transparent"&&!/rgba\(.*,\s*0\)$/.test(t)&&!/\/\s*0\)$/.test(t);Rn=(t,e)=>t.endsWith("%")?e*parseFloat(t)/100:parseFloat(t)||0;La=new WeakMap;ta=new WeakMap;Cr=t=>{try{let e=new URL(t,location.href);return e.protocol==="data:"||e.protocol==="blob:"||e.origin===location.origin}catch{return!1}},_n=new Map;Pa=new WeakMap,Fa=!1;In=new Map;Ir=["Top","Right","Bottom","Left"],hn=(t,e)=>[2*t[0]-e[0],2*t[1]-e[1]],za=t=>t.width<=0||t.height<=0||t.width<=1&&t.height<=1});function Pt(t,e,{omega:n,zeta:o},a){let s=t.x-e;if(o>.9995){let l=t.v+n*s,c=Math.exp(-n*a);t.x=e+(s+l*a)*c,t.v=(t.v-n*l*a)*c}else{let l=n*Math.sqrt(1-o*o),c=(t.v+o*n*s)/l,p=Math.exp(-o*n*a),f=Math.cos(l*a),M=Math.sin(l*a),S=(s*f+c*M)*p;t.x=e+S,t.v=p*l*(c*f-s*M)-o*n*S}let h=Math.max(1,Math.abs(e)),u=Math.abs(t.x-e)<5e-4*h&&Math.abs(t.v)<.005*h;return u&&(t.x=e,t.v=0),!u}function ia(t){return zt.on?Math.min(Math.max(zt.reach*t,zt.reachMin),Math.max(zt.reachMin,zt.reachMax)):0}function Oa(t,e,n=.55){return e>0?Math.sign(t)*e*(1-1/(Math.abs(t)*n/e+1)):0}function mn(t){for(let e=t;e;e=e.parentElement){let n=getComputedStyle(e).backgroundColor;if(Nr(n))return n}return getComputedStyle(document.documentElement).colorScheme.includes("dark")?"black":"white"}function Xr(){let t=document.createElement("canvas"),e=t.getContext("webgl2",{alpha:!0,premultipliedAlpha:!0,antialias:!1});if(!e)return null;let n=(r,i)=>{let x=e.createShader(r);return x?(e.shaderSource(x,i),e.compileShader(x),x):null},o=n(e.VERTEX_SHADER,Wr),a=n(e.FRAGMENT_SHADER,Hr),s=e.createProgram();if(!o||!a||!s)return null;if(e.attachShader(s,o),e.attachShader(s,a),e.linkProgram(s),!e.getProgramParameter(s,e.LINK_STATUS)){for(let r of[o,a])e.getShaderParameter(r,e.COMPILE_STATUS)||console.warn("[liquid-glass] shader failed to compile",e.getShaderInfoLog(r));return null}e.useProgram(s),e.bindBuffer(e.ARRAY_BUFFER,e.createBuffer()),e.bufferData(e.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),e.STATIC_DRAW);let h=e.getAttribLocation(s,"a");e.enableVertexAttribArray(h),e.vertexAttribPointer(h,2,e.FLOAT,!1,0,0);let u=()=>{let r=document.createElement("canvas");return{canvas:r,ctx:r.getContext("2d")}},l=r=>{e.texParameteri(e.TEXTURE_2D,e.TEXTURE_WRAP_S,e.CLAMP_TO_EDGE),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_WRAP_T,e.CLAMP_TO_EDGE),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MAG_FILTER,e.LINEAR),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MIN_FILTER,r?e.LINEAR_MIPMAP_LINEAR:e.LINEAR)},c=r=>{let i=e.createTexture();return e.bindTexture(e.TEXTURE_2D,i),e.texImage2D(e.TEXTURE_2D,0,e.RGBA,1,1,0,e.RGBA,e.UNSIGNED_BYTE,new Uint8Array(4)),l(r),r&&e.generateMipmap(e.TEXTURE_2D),i},p=u(),f=(r,i,x,b)=>{let d=i.width,g=i.height;if(!r.tex||r.w!==d||r.h!==g?(r.tex&&e.deleteTexture(r.tex),r.tex=e.createTexture(),e.bindTexture(e.TEXTURE_2D,r.tex),l(x),e.texStorage2D(e.TEXTURE_2D,x?Math.floor(Math.log2(Math.max(d,g)))+1:1,e.RGBA8,d,g),r.w=d,r.h=g,b=null):e.bindTexture(e.TEXTURE_2D,r.tex),b&&p.ctx){let v=Math.min(d,Math.max(p.canvas.width,b.w)),P=Math.min(g,Math.max(p.canvas.height,b.h));(p.canvas.width!==v||p.canvas.height!==P)&&(p.canvas.width=v,p.canvas.height=P),b={x:Math.min(b.x,d-v),y:Math.min(b.y,g-P),w:v,h:P};let A=p.ctx;A.globalCompositeOperation="copy",A.imageSmoothingEnabled=!1,A.drawImage(i,b.x,b.y,b.w,b.h,0,0,b.w,b.h),e.texSubImage2D(e.TEXTURE_2D,0,b.x,g-b.y-b.h,e.RGBA,e.UNSIGNED_BYTE,p.canvas)}else b=null,e.texSubImage2D(e.TEXTURE_2D,0,0,0,e.RGBA,e.UNSIGNED_BYTE,i);return x&&e.generateMipmap(e.TEXTURE_2D),b??null},M=u(),S=u();if(!M.ctx||!S.ctx)return null;let R=12,L=new Map,G=0,B=(r,i)=>{let x=u();return x.canvas.width=r,x.canvas.height=i,x},E=(r,i,x,b)=>{let d=`${r}x${i}|${x}x${b}`,g=L.get(d);if(!g){if(L.size>=R){let v="",P=1/0;for(let[N,k]of L)k.used<P&&([v,P]=[N,k.used]);let A=L.get(v);for(let N of A?[A.back,A.front]:[])N&&(N.canvas.width=N.canvas.height=0);L.delete(v)}L.set(d,g={back:B(r,i),front:null,used:0})}return x&&!g.front&&(g.front=B(x,b)),g.used=++G,g},y={most:2},T=(r,i)=>{let x=r.refraction;if(!x||r.blob?.material||D(x.blurMix??1)<1)return 0;let b=Math.max(0,x.blur??0)*Math.min(1,Math.max(.05,r.tune?.frostEdge??1))*i;return b>0?D(Math.floor(Math.log2(b*.8)-.5),0,y.most):0},m=new Map,F=u();if(!F.ctx)return null;let U=[],O=new Map,q=.5,ee=400,ue=2e3,_=!1,K=!1,he={back:c(!0),front:c(!1)};e.activeTexture(e.TEXTURE3),e.bindTexture(e.TEXTURE_2D,he.front),e.activeTexture(e.TEXTURE0);let Z=120;e.pixelStorei(e.UNPACK_FLIP_Y_WEBGL,!0),e.pixelStorei(e.UNPACK_PREMULTIPLY_ALPHA_WEBGL,!0),e.uniform1i(e.getUniformLocation(s,"uBack"),0),e.uniform1i(e.getUniformLocation(s,"uFront"),1),e.uniform1i(e.getUniformLocation(s,"uAround"),2);let H={area:15e4,sigma:5,texel:2.5,most:3};e.uniform1i(e.getUniformLocation(s,"uFrostPic"),3);let ce=e.getUniformLocation(s,"uFrostPass"),be=0,X={tex:null,fbo:null,w:0,h:0,broken:!1},re=(r,i)=>{if(X.broken)return!1;if(X.tex&&X.w>=r&&X.h>=i)return!0;let x=Math.max(X.w,r),b=Math.max(X.h,i);return X.tex&&e.deleteTexture(X.tex),X.tex=e.createTexture(),e.activeTexture(e.TEXTURE3),e.bindTexture(e.TEXTURE_2D,X.tex),l(!1),e.texStorage2D(e.TEXTURE_2D,1,e.RGBA8,x,b),X.fbo??=e.createFramebuffer(),e.bindFramebuffer(e.FRAMEBUFFER,X.fbo),e.framebufferTexture2D(e.FRAMEBUFFER,e.COLOR_ATTACHMENT0,e.TEXTURE_2D,X.tex,0),X.broken=e.checkFramebufferStatus(e.FRAMEBUFFER)!==e.FRAMEBUFFER_COMPLETE,e.bindFramebuffer(e.FRAMEBUFFER,null),X.w=x,X.h=b,!X.broken},me=new Map,ze=r=>(me.has(r)||me.set(r,e.getUniformLocation(s,r)),me.get(r)??null),I=[],oe=[],pe=[],w=(r,i,x,b,d)=>{oe.push(r),pe.push(x===void 0?1:b===void 0?2:d===void 0?3:4),I.push(i,x??0,b??0,d??0)},le=new Map,j=()=>{for(let r=0;r<oe.length;r++){let i=r*4,x=I[i],b=I[i+1],d=I[i+2],g=I[i+3],v=le.get(oe[r]);if(v&&v[0]===x&&v[1]===b&&v[2]===d&&v[3]===g)continue;v?[v[0],v[1],v[2],v[3]]=[x,b,d,g]:le.set(oe[r],v=[x,b,d,g]);let P=ze(oe[r]);pe[r]===1?e.uniform1f(P,x):pe[r]===2?e.uniform2f(P,x,b):pe[r]===3?e.uniform3f(P,x,b,d):e.uniform4f(P,x,b,d,g)}},se=new WeakMap,_e=new Set,ie=window.matchMedia("(prefers-reduced-motion: reduce)"),Ve=!1,Ye=document.createElement("canvas");Ye.width=Ye.height=1;let at=Ye.getContext("2d",{willReadFrequently:!0}),Rt=/^(?:#[0-9a-f]{3,8}|(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)|black|white|transparent)$/i,mt=new Map,Ft=r=>{if(!at)return[1,1,1,1];let i=Rt.test(r)&&!/currentcolor/i.test(r),x=i?mt.get(r):void 0;if(x)return[x[0],x[1],x[2],x[3]];let b=document.createElement("span");b.style.color=r,document.body.appendChild(b);let d=getComputedStyle(b).color;b.remove(),at.clearRect(0,0,1,1),at.fillStyle=d,at.fillRect(0,0,1,1);let[g,v,P,A]=at.getImageData(0,0,1,1).data;return i&&(mt.size>400&&mt.clear(),mt.set(r,[g/255,v/255,P/255,A/255])),[g/255,v/255,P/255,A/255]},fe={x:0,y:0,active:!1,moved:!1,mix:0},ye={x:0,y:0,over:null,id:-1},Q=new Map,Ce=!1,Se=r=>r.canvas.parentElement,Ke=r=>!!r.blob&&Math.abs(ye.x-(r.sx-r.bodyX+r.blob.x))<=r.blob.hx&&Math.abs(ye.y-(r.sy+r.blob.y))<=r.blob.hy,Pe=(r,i)=>{if((Math.abs(ye.x-i.sx)>i.hx||Math.abs(ye.y-i.sy)>i.hy)&&!Ke(i))return!1;if(i.free)return!0;let x=Se(r);return!!x&&ye.over instanceof Node&&x.contains(ye.over)&&!x.matches(':disabled, [data-disabled], [aria-disabled="true"]')},Oe=r=>{let i=Se(r);for(let[x,b]of Q){let d=Se(x);if(x!==r&&!b.free&&x.visible&&i&&d&&d!==i&&i.contains(d)&&Pe(x,b))return!1}return!0},Je=(r,i,x)=>{let b=Q.get(r);if(!b)return!1;let d=b.press||b.key,g=lt.on&&d?lt.press:0;if(x){let v=b.glow.x!==g;return b.glow.x=g,b.glow.v=0,v}return Pt(b.glow,g,d?{omega:2*Math.PI/Math.max(lt.rise,.01),zeta:D(1-lt.riseBounce,.05,1)}:{omega:2*Math.PI/Math.max(lt.fade,.01),zeta:1},i)},je=":is([role=option],[role=menuitem],[data-glass-item],[data-glass-pick])",Me=new Map,Qe=(r,i=!1)=>{if(i)return{...Qe(r),...Or};if(r<=0)return kn;if(r>=1)return sa;let x={...kn};for(let b of Object.keys(x))x[b]=gt(kn[b],sa[b],r);return x},Ne=(r,i,x,b,d,g=!1,v=!1)=>{let P=Se(r);if(!P)return null;let A=Me.get(r);A||Me.set(r,A={glow:{x:0,v:0},spread:{x:0,v:0},x:0,y:0,hold:0,level:0,small:0,height:0,by:-1,key:!1,choice:!1,halo:!1,brief:!1});let N=P.getBoundingClientRect();A.glow.x<.08&&(A.spread.x=A.spread.v=0),A.x=i===void 0?0:D(i-(N.left+N.width/2),-N.width/2,N.width/2),A.y=x===void 0?0:D(x-(N.top+N.height/2),-N.height/2,N.height/2),A.choice=!!b,A.halo=g,A.brief=v,A.height=(b??d??P).offsetHeight,A.small=b?0:1-Vt(2,2.4,(d??P).offsetWidth/Math.max(A.height,1));let k=Qe(A.small,A.brief);return A.level=Math.min(Math.max(A.glow.x,0)+(b?k.select:1),k.stack),A.hold=k.hold,Fe(),A},Ie=(r,i,x)=>{let b=Me.get(r);if(!b)return!1;if(x){let N=b.glow.x!==0;return b.glow.x=b.glow.v=b.spread.x=b.spread.v=b.hold=0,N}let d=b.by!==-1||b.key||b.hold>0,g=b.hold>0;b.hold=Math.max(0,b.hold-i);let v=Qe(b.small,b.brief),P=Pt(b.glow,d?b.level:0,{omega:d?v.riseSpeed:v.fadeSpeed,zeta:1},i),A=Pt(b.spread,d||b.glow.x>.004?1:0,{omega:v.spreadSpeed,zeta:1},i);return g||P||A&&b.glow.x>.004},We=r=>{let i=Me.get(r);if(!i||i.glow.x<=.004)return;let x=Qe(i.small,i.brief),b=Math.max(.5,r.grow??1),d=D(i.spread.x),g=i.choice?x.selectReach+x.selectSpread*d:x.reach+x.spread*d;return{x:i.x/b,y:i.y/b,r:i.height*g,amount:Math.max(0,i.glow.x)*x.amount,blob:1,halo:i.halo?{around:"body",amount:x.halo}:void 0}},Ge=new Map,bt=r=>{let i=Ge.get(r);return i||Ge.set(r,i={x:{x:0,v:0},y:{x:0,v:0},by:null,driftX:0,driftY:0,own:null,moved:"",scaled:""}),i},kt=(r,i)=>{let x=r.getBoundingClientRect();return{x:x.left+x.width/2-i.x.x,y:x.top+x.height/2-i.y.x}},Ct=(r,i)=>{i.by=null,r.held=!1},Ze=(r,i,x)=>{let b=Ge.get(r);if(!b&&r.grow===void 0)return!1;let d=Se(r);if(!d)return!1;let g=b??bt(r);g.by&&(r.pull!==!0||!ke.on)&&Ct(r,g);let v=1,P=1,A=!1;if(x)g.x.x=g.x.v=g.y.x=g.y.v=g.driftX=g.driftY=0;else if(g.by||g.x.x!==0||g.y.x!==0||g.x.v!==0||g.y.v!==0||g.driftX!==0||g.driftY!==0){let nt=Math.max(d.offsetWidth,1),tt=Math.max(d.offsetHeight,1),Xe=Math.max(nt,tt),qe=Xe<=ke.smallUntil,yt=0,Xt=0,ge=g.by;if(ge){let $e=kt(d,g),un=qe?ge.nowX-ge.x-($e.x-ge.cx):ge.nowX-D(ge.nowX,$e.x-nt/2,$e.x+nt/2),Ue=qe?ge.nowY-ge.y-($e.y-ge.cy):ge.nowY-D(ge.nowY,$e.y-tt/2,$e.y+tt/2),xt=qe?ke.smallReach+ke.smallReachPerPx*Xe:Math.min(ke.reachMax,ke.reach+ke.reachPerPx*Xe);yt=Oa(un,xt,ke.resistance),Xt=Oa(Ue,xt,ke.resistance),i>0&&(g.driftX+=(($e.x-ge.lastX)/i-g.driftX)*Math.min(1,i*ke.driftIn),g.driftY+=(($e.y-ge.lastY)/i-g.driftY)*Math.min(1,i*ke.driftIn)),ge.lastX=$e.x,ge.lastY=$e.y}else g.driftX=Math.abs(g.driftX)<1?0:g.driftX*Math.exp(-i*ke.driftOut),g.driftY=Math.abs(g.driftY)<1?0:g.driftY*Math.exp(-i*ke.driftOut);let Mt=ge?{omega:2*Math.PI/(ke.follow+ke.followPerPx*ge.size),zeta:1}:{omega:2*Math.PI/ke.release,zeta:1-ke.releaseBounce},Bn=Pt(g.x,yt,Mt,i),Kt=Pt(g.y,Xt,Mt,i),Dn=qe?ke.smallStretchMax:ke.stretchMax,yn=($e,un,Ue)=>Math.min(Dn,ke.stretch*Math.abs($e.x)/un+ke.stretchPerSpeed*Math.abs($e.v)+ke.stretchPerDrift*Math.abs(Ue)),Mn=yn(g.x,nt,g.driftX),Sn=yn(g.y,tt,g.driftY);v=(1+Mn)/Math.sqrt(1+Sn),P=(1+Sn)/Math.sqrt(1+Mn),A=!!ge||Bn||Kt||g.driftX!==0||g.driftY!==0}let N=Math.abs(g.x.x)>.01||Math.abs(g.y.x)>.01,k=`${g.x.x.toFixed(3)}px`,te=`${g.y.x.toFixed(3)}px`,V=N?g.own?`calc(${g.own[0]} + ${k}) calc(${g.own[1]??"0px"} + ${te})`:`${k} ${te}`:"",W=r.grow??1,ve=Math.abs(v-1)<1e-4&&Math.abs(P-1)<1e-4,He=ve?W===1?"":W.toFixed(4):`${(W*v).toFixed(5)} ${(W*P).toFixed(5)}`;(V!==g.moved||He!==g.scaled)&&(A=!0),V!==g.moved&&(d.style.translate=g.moved=V),He!==g.scaled&&(d.style.scale=g.scaled=He);let Be=r.pulled??(r.pulled={x:0,y:0,sx:1,sy:1});return Be.x=N?g.x.x:0,Be.y=N?g.y.x:0,Be.sx=ve?1:v,Be.sy=ve?1:P,A},C=r=>{let i=fe.x-r.screenX,x=fe.y-r.screenY,b=Math.hypot(i,x),d=r.cursorLight?fe.mix:0;return{aim:d>0&&b>.5?Math.round(Math.atan2(x,i)*(360/Math.PI))*Math.PI/360:-Math.PI/2,mix:d}},J=(r,i)=>{let x=lt.on&&i.pointerLight!==!1?D(r.glow.x):0;if(x<=0)return null;let b=.2126*i.surface[0]+.7152*i.surface[1]+.0722*i.surface[2],d=r.onBlob&&r.blob?Math.max(r.blob.hx,r.blob.hy):Math.max(i.hx,i.hy),g=D(lt.size*2*d,lt.sizeMin,Math.max(lt.sizeMin,lt.sizeMax));return[r.x,r.y,g,x*D(gt(lt.strengthDark,lt.strength,Vt(.25,.6,b)))]},Y=4,de=Array.from({length:Y},(r,i)=>["uNear","uNearShape","uNearTint","uNearLine","uNearLook","uNearShade","uNearMirror","uNearGlow","uNearLight"].map(x=>`${x}[${i}]`)),Ee=Array.from({length:Y},(r,i)=>`uNearPair[${i}]`),we=de[0].length*4+2,ne=r=>r.refraction?r.strength*Math.max(0,r.tune?.mirror??1)*D((1-r.refraction.frost)/.4):0,$=r=>{let i=r.reflection?D(r.reflection.height*xe.reach,xe.reachMin,Math.max(xe.reachMin,xe.reachMax)):0;return{deep:Math.max(.01,xe.depth)*Math.max(1,Math.min(r.hx,r.hy,i||1/0)),reach:ne(r)>0&&r.reflection?i:0,soft:Math.max(0,xe.soft)*i}},ae=new Map,Re=new Set,et=!1,_t=(r,i)=>{let x=Se(r);if(!x||!i||i.width<2||i.height<2)return null;let b=i.scale&&i.scale>0?i.scale:1,d=Math.max(0,Math.min(i.radius,i.hx-.5,i.hy-.5)),g=i.refraction?(i.band??0)*i.unit:0;return{v:r,m:i,host:x,g:b,sx:i.screenX,sy:i.screenY,x:i.screenX+i.bodyX*b,y:i.screenY,hx:Math.max(i.hx,.5*i.unit)*b,hy:Math.max(i.hy,.5*i.unit)*b,r:d*b,fr:Math.min(Math.max(d,g),Math.max(0,Math.min(i.hx,i.hy)-.5))*b,rest:Cn*i.unit*b,du:i.unit*b}},Bt=(r,i,x,b,d)=>{let g=1/r.du,v=i.m,P=v.refraction,A=v.border?Math.max(0,v.borderWidth??1):0,N=v.border??v.color;d.push((i.x-r.sx)*g,(i.y-r.sy)*g,i.hx*g,i.hy*g),d.push(i.r*g,i.fr*g,Math.max(x*g,.001),Math.max(v.bevel,2)*i.du*g),d.push(v.color[0],v.color[1],v.color[2],P?D(P.frost):0),d.push(N[0],N[1],N[2],A>0?D(v.borderAlpha??1):0),d.push((P?.refract??0)*i.du*g,P?1:0,A*i.g*g,C(v).aim),d.push(v.shadow*v.strength,v.shadowSoftness*i.du*g,v.shadowOffset*i.du*g,i.du*g);let k=$(v),te=ne(r.m);d.push(k.deep*i.g*g,k.reach*i.g*g,k.soft*i.g*g,te>0?ne(v)/te:0);let V=v.glow??We(i.v);V?d.push((i.sx+V.x*i.g-r.sx)*g,(i.sy+V.y*i.g-r.sy)*g,V.r*i.g*g,Math.max(0,V.amount)):d.push(0,0,1,0);let W=Q.get(i.v),ve=W?J(W,v):null;ve?d.push((i.sx+ve[0]*i.g-r.sx)*g,(i.sy+ve[1]*i.g-r.sy)*g,ve[2]*i.g*g,ve[3]):d.push(0,0,1,0),d.push(r.host.compareDocumentPosition(i.host)&Node.DOCUMENT_POSITION_FOLLOWING?1:0,b)},rn=r=>{let i=[],x=new Set;for(let v of _e){if(v.button!==!0||!v.visible)continue;x.add(v);let P=r.get(v);P===void 0&&r.set(v,P=v.lens(!1));let A=_t(v,P);A&&i.push(A)}Re=x;let b=new Set,d=new Set,g=new Set;for(let v of i){let P=[];for(let V of i){if(V===v||v.host.contains(V.host)||V.host.contains(v.host))continue;let W=ia(Math.min(v.rest,V.rest));if(W<=0)continue;let ve=Math.max(Math.abs(V.x-v.x)-v.hx-V.hx,Math.abs(V.y-v.y)-v.hy-V.hy),He=W*(1-Vt(.5,1,ve/W));He>.05&&P.push({b:V,gap:ve,k:He,join:(1-Vt(W/4,W/2,ve))*D(zt.light)})}P.sort((V,W)=>V.gap-W.gap);let A=[],N=[];for(let{b:V,k:W,join:ve}of P.slice(0,Y))Bt(v,V,W,ve,A),N.push(V.host);let k=ae.get(v.v);((k?.length??0)!==A.length||A.some((V,W)=>V!==k[W]))&&b.add(v.v),A.length?(ae.set(v.v,A),g.add(v.v)):ae.delete(v.v);let te=v.v.near??[];(te.length!==N.length||N.some(V=>!te.includes(V)))&&(v.v.near=N.length?N:void 0,d.add(v.v))}for(let v of[...ae.keys()])g.has(v)||(ae.delete(v),b.add(v));return{changed:b,regrouped:d}},Te={grain:32,most:.85},ct=(r,i,x,b,d,g)=>{let v=i.refraction;if(!v?.part||g||(v.blur??0)>0||(v.radial??0)>0||v.bezel&&v.bezel.depth>0||v.magnify<=-1||i.blob||i.droplet&&i.droplet.r>0||i.droplets?.length||r.button===!0&&zt.on&&ae.get(r)?.length)return null;let P=i.unit,A=v.magnify>=0?1:1/(1+v.magnify),N=Math.max(i.hx,P/2)+2,k=Math.max(i.hy,P/2)+2,te=Math.abs(v.refract)*(1+.35*Math.abs(v.dispersion))*P,V=Math.max(v.blurCenter,v.blurEdge)+Math.log2(Math.max(P*x/2.27,.001)),W=2**(Math.ceil(Math.max(V,0))+2)+4,ve=(Xe,qe,yt)=>{let Xt=Math.max(0,Math.floor(D(Xe*x,0,yt)-W)),ge=Math.min(yt,Math.ceil(D(qe*x,0,yt)+W)),Mt=Math.min(yt,Math.ceil((ge-Xt)/Te.grain)*Te.grain);return[Math.max(0,Math.min(Xt,yt-Mt)),Mt]},[He,Be]=ve(i.cx+Math.min(0,A*(i.bodyX-N))-te,i.cx+Math.max(0,A*(i.bodyX+N))+te,b),[nt,tt]=ve(i.cy-A*k-te,i.cy+A*k+te,d);return Be*tt<Te.most*b*d?{x:He,y:nt,w:Be,h:tt}:null},rt=(r,i)=>!r||!!i&&r.x<=i.x&&r.y<=i.y&&r.x+r.w>=i.x+i.w&&r.y+r.h>=i.y+i.h,dt={pad:3,most:.85},Lt=(r,i,x,b,d,g)=>{if(d||g||r.blob||r.droplet&&r.droplet.r>0||r.droplets?.length)return null;let v=r.unit,P=Math.max(r.hx/v,.5),A=Math.max(r.hy/v,.5),N=P,k=A,te=A;if(r.shadow*r.strength>0){let Xe=r.shadowSoftness,qe=r.shadowOffset;if(!(Xe>0)||!Number.isFinite(qe))return null;N=P+1.5*Xe,k=A+Math.max(0,Xe-qe,1.5*Xe-1.6*qe),te=A+Math.max(0,Xe+qe,1.5*Xe+1.6*qe)}let V=v*i,W=(r.cx+r.bodyX)/v,ve=r.cy/v,He=Math.max(0,Math.floor((W-N)*V)-dt.pad),Be=Math.min(x,Math.ceil((W+N)*V)+dt.pad),nt=Math.max(0,Math.floor((ve-k)*V)-dt.pad),tt=Math.min(b,Math.ceil((ve+te)*V)+dt.pad);return Be>He&&tt>nt&&(Be-He)*(tt-nt)<dt.most*x*b?{x:He,y:nt,w:Be-He,h:tt-nt}:null},vt=(r,i,x,b)=>{let d=b!==void 0?b:r.lens(i),g=se.get(r);if(g||se.set(r,g={sent:[],box:""}),!d||d.width<2||d.height<2){r.ctx.clearRect(0,0,r.canvas.width,r.canvas.height),g.sent.length=0;return}let v=`${d.left}|${d.top}|${d.width}|${d.height}`;if(v!==g.box){g.box=v;let z=r.canvas.style;z.left=`${d.left}px`,z.top=`${d.top}px`,z.width=`${d.width}px`,z.height=`${d.height}px`}let P=Math.min(window.devicePixelRatio||1,2),A=Math.max(2,Math.round(d.width*P)),N=Math.max(2,Math.round(d.height*P));(r.canvas.width!==A||r.canvas.height!==N)&&(r.canvas.width=A,r.canvas.height=N,g.sent.length=0);let k=d.unit,te=d.refraction,V=!0,W,ve,He=!!te&&te.paint.length>1,Be=T(d,P),nt=te?.part?ct(r,d,P,A,N,Be):null;if(te){W=m.get(r),W||m.set(r,W={back:{tex:null,w:0,h:0},front:{tex:null,w:0,h:0},w:0,h:0,skip:0,at:0,held:null});let z=performance.now(),ot=W.w===A&&W.h===N&&W.skip===Be,st=rt(W.held,nt);if(V=!x&&ot&&st&&z-W.at<Z,!V){let pt=Be?Math.max(2,Math.ceil(A/2**Be)):A,Ot=Be?Math.max(2,Math.ceil(N/2**Be)):N,it=E(pt,Ot,He?A:0,He?N:0);it.back.ctx.setTransform(1,0,0,1,0,0),it.back.ctx.clearRect(0,0,pt,Ot),Be?it.back.ctx.setTransform(pt/d.width,0,0,Ot/d.height,0,0):it.back.ctx.setTransform(P,0,0,P,0,0),He&&it.front&&(it.front.ctx.setTransform(1,0,0,1,0,0),it.front.ctx.clearRect(0,0,A,N),it.front.ctx.setTransform(P,0,0,P,0,0)),V=te.paint(it.back.ctx,(it.front??S).ctx)===!1&&ot&&st,V||(ve=it,W.w=A,W.h=N,W.skip=Be,W.at=z)}}I.length=oe.length=pe.length=0;let tt=te?D((1-te.frost)/.4):0,Xe=d.strength*Math.max(0,d.tune?.mirror??1)*tt,qe=Xe>.001?d.reflection:void 0;if(i&&d.reflection&&!qe){let z=O.get(r);z&&(z.due=!0)}let yt;if(qe){let z=O.get(r);z||O.set(r,z={pic:{tex:null,w:0,h:0},w:0,h:0,at:0,left:0,top:0,reach:0,due:!0,timer:0,busy:!1});let ot=z,st=D(qe.height*xe.reach,xe.reachMin,Math.max(xe.reachMin,xe.reachMax)),pt=Math.max(2,Math.ceil((d.width+2*st)*q)),Ot=Math.max(2,Math.ceil((d.height+2*st)*q)),it=performance.now();if((i||qe.live&&x||z.w!==pt||z.h!==Ot||z.reach!==st)&&(z.due=!0),z.due&&z.w&&_&&!qe.live&&it-z.at<ue)z.busy=!0;else if(z.due&&z.w&&it-z.at<ee)z.timer||(z.timer=window.setTimeout(()=>{ot.timer=0,O.get(r)===ot&&(r.repaint=!0,Fe())},ee-(it-z.at)));else if(z.due){z.due=!1,(F.canvas.width!==pt||F.canvas.height!==Ot)&&(F.canvas.width=pt,F.canvas.height=Ot);let zn=F.ctx;zn.setTransform(1,0,0,1,0,0),zn.clearRect(0,0,pt,Ot),zn.setTransform(q,0,0,q,st*q,st*q),qe.paint(zn,st),yt=z,z.w=pt,z.h=Ot,z.at=it,z.left=d.left,z.top=d.top,z.reach=st,U.push(z),V=!1}w("uAroundBox",(z.left-d.left-z.reach)/k,(z.top-d.top-z.reach)/k,z.w/q/k,z.h/q/k),w("uAroundScale",q*k),w("uReach",st/k)}else w("uAroundBox",0,0,1,1),w("uAroundScale",1),w("uReach",0);w("uTextured",te?1:0),w("uRefract",te?.refract??0),w("uMag",te?.magnify??0),w("uDisp",te?.dispersion??0),w("uBlurCenter",te?.blurCenter??0),w("uBlurEdge",te?.blurEdge??0),w("uBlurShift",Math.log2(Math.max(k*P/2.27,.001))),w("uFrost",te?.frost??0),w("uBackSkip",Be),w("uFrostBlur",Math.max(0,te?.blur??0)/k),w("uFrostMix",D(te?.blurMix??1));let Xt=Math.max(0,te?.radial??0);w("uRadial",Xt*window.innerWidth/k,Xt*window.innerHeight/k);let ge=te?.bezel&&te.bezel.depth>0?te.bezel:void 0;w("uBezel",ge?ge.depth/k:0,ge?ge.bend/k:0,ge?D(ge.zoom??1,.25,8):1,ge?Math.max(0,ge.split??0):0),w("uBezelShine",ge?D(ge.shine??0):0),w("uCssPx",1/k),w("uSize",A,N),w("uUnit",k*P),w("uDevicePx",1/(k*P)),w("uCenter",d.cx/k,d.cy/k),w("uHalf",Math.max(d.hx/k,.5),Math.max(d.hy/k,.5));let Mt=Math.max(0,Math.min(d.radius,d.hx-.5,d.hy-.5)/k);w("uRadius",Mt);let Bn=te?ge?ge.depth/k:d.band??0:0;w("uBand",Bn);let Kt=z=>Math.min(Math.max(z,Bn),Math.max(0,(Math.min(d.hx,d.hy)-.5)/k));w("uFieldRadius",Kt(Mt));let[Dn,yn,Mn,Sn]=d.corners?d.corners.map(z=>Math.max(0,Math.min(z,d.hx-.5,d.hy-.5)/k)):[Mt,Mt,Mt,Mt];w("uCorners",Dn,yn,Mn,Sn),w("uFieldCorners",Kt(Dn),Kt(yn),Kt(Mn),Kt(Sn)),w("uBodyX",d.bodyX/k),w("uDrop",(d.droplet?.x??0)/k,(d.droplet?.r??0)/k,(d.droplet?.k??0)/k);let $e=d.droplets,un=$e?Math.min(Na.length,$e.length):0;w("uDropCount",un);for(let z=0;z<un;z++)w(Na[z],$e[z].x/k,$e[z].y/k,$e[z].r/k,$e[z].k/k);let Ue=d.blob;w("uBlob",(Ue?.x??0)/k,(Ue?.y??0)/k,(Ue?.hx??0)/k,(Ue?.hy??0)/k),w("uBlobShape",(Ue?.r??0)/k,(Ue?.k??0)/k),w("uBlobNeck",(Ue?.neck?.x??0)/k,(Ue?.neck?.w??0)/k),w("uBlobFade",Ue?.fade?.amount??0,Ue?.fade?.reach??.5);let xt=Ue?.material;w("uBlobMat",D(xt?.frost??0),Math.max(0,xt?.blur??0)/k,Math.max(.05,xt?.bendCurve??1.6),.35*Math.max(.05,xt?.bendDepth??1)),w("uBlobLine",Math.max(0,xt?.borderWidth??0)/k,D(xt?.borderAlpha??0),xt?1:0,D(xt?.borderShade??1));let Jn=xt?.color??d.color;w("uBlobLook",Jn[0],Jn[1],Jn[2],Math.max(0,xt?.saturation??d.tune?.saturation??1)),w("uBevel",Math.max(d.bevel,2));let St=d.tune??{};w("uRim",.55*d.strength*(St.rim??1)),w("uCaustic",.08*d.strength*(St.caustic??1)),w("uInner",.1*d.strength*(St.inner??1)),w("uTopRefl",.3*d.strength*(St.reflection??1)),w("uTopBase",.02*d.strength*(St.reflection??1)),w("uRimWidth",Math.max(.05,St.rimWidth??1)),w("uFresnel",.02*(St.fresnel??1));let Ea=d.reflection?D(d.reflection.height*xe.reach,xe.reachMin,Math.max(xe.reachMin,xe.reachMax)):0,Er=Math.max(.01,xe.depth)*Math.max(1,Math.min(d.hx,d.hy,Ea||1/0))/k;w("uMirror",D(xe.line)*Xe,xe.band*Xe,Er,D(xe.dim)),w("uSoft",Math.max(0,xe.soft)*Ea/k);let Qn=Math.max(xe.near+xe.mid+xe.far,.001);w("uSeen",xe.near/Qn,xe.mid/Qn,xe.far/Qn,Math.max(0,xe.gain)),w("uBounce",Math.max(0,xe.bounce),D(xe.tint)*tt),w("uFall",Math.max(.05,xe.fall)),w("uUnder",Math.max(0,xe.under),Math.max(xe.under+.001,xe.underFull)),w("uBendCurve",Math.max(.05,St.bendCurve??1.6)),w("uEdgeBand",.35*Math.max(.05,St.bendDepth??1)),w("uSaturation",Math.max(0,St.saturation??1)),w("uFrostEdge",Math.max(.05,St.frostEdge??1)),w("uShadow",d.shadow*d.strength),w("uShadowSoft",d.shadowSoftness),w("uShadowOffset",d.shadowOffset),w("uShadowFlush",d.shadowFlush?1:0),w("uSurface",...d.surface),w("uColor",...d.color),w("uEdgeClear",d.edgeClear),w("uBorder",...d.border??d.color);let ea=d.outline&&d.outline.alpha>0?Math.max(0,d.outline.width):0;w("uBorderWidth",d.border?(Math.max(0,d.borderWidth??1)+ea)/k:0),w("uOutline",...d.outline?.color??d.color,ea?D(d.outline.alpha):0),w("uOutlineWidth",ea/k),w("uBorderAlpha",D(d.borderAlpha??1));let{aim:Ta,mix:Tr}=C(d);w("uLightDir",Math.cos(Ta),Math.sin(Ta)),w("uLightMix",Tr);let It=d.glow??We(r);w("uGlow",(It?.x??0)/k,(It?.y??0)/k,(It?.r??0)/k,Math.max(0,It?.amount??0)),w("uGlowHalo",It?.halo?It.halo.around==="blob"&&Ue?2:1:0,D(It?.halo?.amount??0)),w("uGlowBlob",D(It?.blob??1));let De=Q.get(r),jt=d.lightOf&&d.lightOf!==r?Q.get(d.lightOf):void 0;if(jt)De={...jt,x:jt.x+jt.sx-jt.bodyX-d.screenX,y:jt.y+jt.sy-d.screenY};else if(lt.on&&d.pointerLight!==!1){if(!De){let ot=Se(r);De={glow:{x:0,v:0},x:0,y:0,press:!1,key:!1,free:!!ot&&getComputedStyle(ot).pointerEvents==="none",sx:0,sy:0,hx:0,hy:0,bodyX:0,blob:null,onBlob:!1},Q.set(r,De)}De.sx=d.screenX+d.bodyX,De.sy=d.screenY,De.hx=d.hx,De.hy=d.hy,De.bodyX=d.bodyX,De.blob=Ue?{x:Ue.x,y:Ue.y,hx:Ue.hx,hy:Ue.hy}:null;let z=De.press||ye.id!==-1&&Pe(r,De)&&Oe(r);z!==De.press&&(Ce=!0,z&&(De.x=ye.x-d.screenX,De.y=ye.y-d.screenY,De.onBlob=Ke(De)&&(Math.abs(ye.x-De.sx)>De.hx||Math.abs(ye.y-De.sy)>De.hy))),De.press=z}let En=De?J(De,d):null;En?w("uLight",En[0]/k,En[1]/k,En[2]/k,En[3]):w("uLight",0,0,1,0);let qt=r.button===!0&&zt.on?ae.get(r):void 0,Gn=qt?Math.min(Y,qt.length/we):0;w("uNearCount",Gn),Gn&&w("uNearFade",Math.max(.01,zt.lightFade));for(let z=0;z<Gn;z++){let ot=de[z];for(let st=0;st<ot.length;st++){let pt=z*we+st*4;w(ot[st],qt[pt],qt[pt+1],qt[pt+2],qt[pt+3])}w(Ee[z],qt[z*we+we-2],qt[z*we+we-1])}if(V&&g.sent.length===I.length&&I.every((z,ot)=>z===g.sent[ot]))return;g.sent=I.slice(),(t.width<A||t.height<N)&&(t.width=Math.max(t.width,A),t.height=Math.max(t.height,N)),e.viewport(0,0,A,N),e.activeTexture(e.TEXTURE0),W&&ve?W.held=f(W.back,ve.back.canvas,!0,nt):e.bindTexture(e.TEXTURE_2D,W?.back.tex??he.back),e.activeTexture(e.TEXTURE1),W&&ve?.front&&He?f(W.front,ve.front.canvas,!1):e.bindTexture(e.TEXTURE_2D,He&&W?.front.tex||he.front),e.activeTexture(e.TEXTURE2),yt?f(yt.pic,F.canvas,!0):e.bindTexture(e.TEXTURE_2D,qe&&O.get(r)?.pic.tex||he.back),j();let Ra=te&&!Ue?.material?Math.max(0,te.blur??0)*Math.min(1,Math.max(.05,St.frostEdge??1))*P:0,Ut=Ra>=H.sigma&&4*d.hx*d.hy*P*P>=H.area?Math.min(H.most,Math.floor(Ra/H.texel)):0,ka=Ut>=2?Math.ceil(A/Ut)+1:0,Ca=Ut>=2?Math.ceil(N/Ut)+1:0;if(Ut>=2&&re(ka,Ca)){let z=1/(Ut*X.w),ot=1/(Ut*X.h);e.activeTexture(e.TEXTURE3),e.bindTexture(e.TEXTURE_2D,he.front),e.bindFramebuffer(e.FRAMEBUFFER,X.fbo),e.invalidateFramebuffer(e.FRAMEBUFFER,[e.COLOR_ATTACHMENT0]),e.viewport(0,0,ka,Ca),e.uniform4f(ce,1,Ut,z,ot),e.drawArrays(e.TRIANGLES,0,3),e.bindFramebuffer(e.FRAMEBUFFER,null),e.viewport(0,0,A,N),e.bindTexture(e.TEXTURE_2D,X.tex),e.uniform4f(ce,2,Ut,z,ot),be=2}else be&&(e.uniform4f(ce,0,1,0,0),be=0);let ft=Lt(d,P,A,N,Gn,!!It?.halo);ft&&(e.enable(e.SCISSOR_TEST),e.scissor(ft.x,N-ft.y-ft.h,ft.w,ft.h)),e.drawArrays(e.TRIANGLES,0,3),r.ctx.clearRect(0,0,A,N),ft?(e.disable(e.SCISSOR_TEST),r.ctx.drawImage(t,ft.x,t.height-N+ft.y,ft.w,ft.h,ft.x,ft.y,ft.w,ft.h)):r.ctx.drawImage(t,0,t.height-N,A,N,0,0,A,N),r.drawn?.()},Le=new Set,Dt=r=>{let i=!1;for(let x of[...Le])x(r)?i=!0:Le.delete(x);return i},ht=!1,wt=0,on=r=>{let i=wt?Math.min((r-wt)/1e3,.03333333333333333):.016666666666666666;wt=r,ht=Dt(i),ht?requestAnimationFrame(on):wt=0},At=()=>{ht||!Le.size||(ht=!0,requestAnimationFrame(on))},sn=0,Gt=0,Yt=r=>{if(sn=0,Ve)return;let i=Gt?Math.min((r-Gt)/1e3,1/30):1/60;Gt=r;let x=ie.matches,b=fe.active&&!x?1:0,d=fe.mix;fe.mix+=(b-fe.mix)*Math.min(1,i*6),Math.abs(fe.mix-b)<.002&&(fe.mix=b);let g=fe.moved||fe.mix!==d;fe.moved=!1;let v=fe.mix!==b;_=K||v,Dt(i)&&(v=_=!0);let P=zt.on;if(!P&&ae.size){for(let k of ae.keys())k.near=void 0,k.dirty=!0;ae.clear()}let A=[],N=et;et=!1;for(let k of _e){let te=k.step(i,x),V=Ze(k,i,x),W=te||V,ve=Je(k,i,x),He=Ie(k,i,x),Be=ve||He;(W||Be)&&(v=_=!0);let nt=P&&k.button===!0;if(nt&&k.visible!==Re.has(k)&&(N=!0),!k.visible)continue;let tt=k.repaint===!0;if(W||Be||k.dirty||tt||g){let Xe=k.dirty;k.dirty=!1,k.repaint=!1,nt?A.push({v:k,refresh:Xe,repaint:W||Xe||tt}):vt(k,Xe,W||Xe||tt)}}if(P&&(A.length||N)){let k=new Map;for(let W of A)k.set(W.v,W.v.lens(W.refresh));let{changed:te,regrouped:V}=rn(k);for(let W of A)vt(W.v,W.refresh,W.repaint||V.has(W.v),k.get(W.v));for(let W of te)W.visible&&!A.some(ve=>ve.v===W)&&vt(W,!1,V.has(W),k.get(W))}if(Ce&&(v=!0),Ce=!1,v)for(let k of U)k.busy=!0;if(U.length=0,K=v,v)Fe();else{sn||(Gt=0);let k=!1;for(let[te,V]of O)V.busy&&(V.busy=!1,V.due=!0,V.at=0,te.repaint=!0,k=!0);k&&Fe()}},Fe=()=>{!sn&&!Ve&&(sn=requestAnimationFrame(Yt))},ln=()=>{for(let r of _e)r.dirty=!0;Fe()};window.addEventListener("pointermove",r=>{r.pointerType==="mouse"&&(fe.x=r.clientX,fe.y=r.clientY,fe.active=!0,fe.moved=!0,Fe())},{passive:!0}),document.documentElement.addEventListener("pointerleave",()=>{fe.active=!1,fe.moved=!0,Fe()}),window.addEventListener("pointerdown",r=>{if(!ke.on||r.button!==0||ie.matches||!(r.target instanceof Node)||oa.has(r))return;let i=null,x=null;for(let g of _e){let v=Se(g);if(!(g.pull!==!0||!v||!v.contains(r.target)||v.matches(':disabled, [data-disabled], [aria-disabled="true"]'))){if(Ge.get(g)?.by)return;(!x||x.contains(v))&&(i=g,x=v)}}if(!i||!x)return;let b=bt(i);if(!b.moved){let g=getComputedStyle(x).translate;b.own=!g||g==="none"?null:g.split(" ")}let d=kt(x,b);b.by={id:r.pointerId,x:r.clientX,y:r.clientY,nowX:r.clientX,nowY:r.clientY,cx:d.x,cy:d.y,lastX:d.x,lastY:d.y,size:Math.max(x.offsetWidth,x.offsetHeight)},b.driftX=b.driftY=0,i.held=!0,Fe()},{passive:!0,capture:!0}),window.addEventListener("pointermove",r=>{for(let i of Ge.values())i.by?.id===r.pointerId&&(i.by.nowX=r.clientX,i.by.nowY=r.clientY,Fe())},{passive:!0,capture:!0});let xn=r=>{for(let[i,x]of Ge)x.by?.id===r.pointerId&&(Ct(i,x),Fe())};window.addEventListener("pointerup",xn,{passive:!0,capture:!0}),window.addEventListener("pointercancel",xn,{passive:!0,capture:!0});let vn=()=>{fe.moved=!0,Fe()};window.addEventListener("pointermove",r=>{!lt.on||r.pointerId!==ye.id||(ye.x=r.clientX,ye.y=r.clientY,ye.over=r.target,vn())},{passive:!0,capture:!0}),window.addEventListener("pointerdown",r=>{!lt.on||r.button!==0||oa.has(r)||(ye.x=r.clientX,ye.y=r.clientY,ye.over=r.target,ye.id=r.pointerId,vn())},{passive:!0,capture:!0});let Fn=r=>{if(r.pointerId===ye.id){ye.id=-1;for(let i of Q.values())i.press=!1;vn()}};window.addEventListener("pointerup",Fn,{passive:!0,capture:!0}),window.addEventListener("pointercancel",Fn,{passive:!0,capture:!0}),window.addEventListener("pointerdown",r=>{if(r.button!==0||oa.has(r)||!(r.target instanceof Node))return;let i=r.target instanceof Element?r.target.closest(je):null,x=i&&!i.matches('[data-disabled], [aria-disabled="true"]')?i:null,b=null,d=null;for(let v of _e){let P=Se(v);!P||P.matches(':disabled, [data-disabled], [aria-disabled="true"]')||(v.button===!0?!(v.pressArea??P).contains(r.target):!x||v.choices===!1||!v.visible||!P.contains(x))||(!d||d.contains(P))&&(b=v,d=P)}let g=b&&Ne(b,r.clientX,r.clientY,b.button===!0?void 0:x??void 0);g&&(g.by=r.pointerId)},{passive:!0,capture:!0});let ya=r=>{for(let i of Me.values())i.by===r.pointerId&&(i.by=-1,Fe())};window.addEventListener("pointerup",ya,{passive:!0,capture:!0}),window.addEventListener("pointercancel",ya,{passive:!0,capture:!0});let Ma=r=>{if(r.key!==" "&&r.key!=="Enter")return;let i=r.type==="keydown";if(i&&r.repeat)return;if(!i){for(let P of Me.values())P.key=!1;return Fe()}let x=document.activeElement;if(!x)return;let b=x.closest(je),d=b&&!b.matches('[data-disabled], [aria-disabled="true"]')?b:null,g=null,v=null;for(let P of _e){let A=Se(P);if(!(!A||A.matches(':disabled, [data-disabled], [aria-disabled="true"]')))if(P.button===!0){if(!x.contains(P.canvas))continue;let N=Ne(P);N&&(N.key=!0)}else d&&P.choices!==!1&&P.visible&&A.contains(d)&&(!v||v.contains(A))&&(g=P,v=A)}if(g&&d){let P=d.getBoundingClientRect(),A=Ne(g,P.left+P.width/2,P.top+P.height/2,d);A&&(A.key=!0)}Fe()};window.addEventListener("keydown",Ma,!0),window.addEventListener("keyup",Ma,!0),window.addEventListener("focusout",()=>{for(let r of Me.values())r.key=!1;Fe()},!0);let Sa=r=>{if(r.key!==" "&&r.key!=="Enter")return;let i=r.type==="keydown";if(i&&(!lt.on||r.repeat))return;let x=document.activeElement;for(let[b,d]of Q){let g=i&&!d.free&&!!x&&x.contains(b.canvas);g&&!d.key&&!d.press&&(d.x=d.bodyX,d.y=0),d.key=g}Fe()};return window.addEventListener("keydown",Sa,!0),window.addEventListener("keyup",Sa,!0),window.addEventListener("focusout",()=>{for(let r of Q.values())r.key=!1;Fe()},!0),new MutationObserver(ln).observe(document.documentElement,{attributes:!0,attributeFilter:["class","data-theme","style"]}),new MutationObserver(ln).observe(document.body,{attributes:!0,attributeFilter:["data-theme"],subtree:!0}),window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change",ln),window.addEventListener("resize",ln,{passive:!0}),t.addEventListener("webglcontextlost",()=>{Ve=!0;for(let r of _e)r.lost(),r.ctx.clearRect(0,0,r.canvas.width,r.canvas.height);for(let[r,i]of Ge){let x=Se(r);r.held=!1,x&&i.moved&&(x.style.translate=""),x&&i.scaled&&(x.style.scale="")}Ge.clear(),At(),On=void 0}),{add:r=>{_e.add(r),et=!0,Fe()},remove:r=>{_e.delete(r),Q.delete(r),Me.delete(r),r.button===!0&&(et=!0,Fe()),ae.delete(r),Re.delete(r),r.near=void 0;let i=Ge.get(r);if(i){Ge.delete(r),r.held=!1;let d=Se(r);d&&i.moved&&(d.style.translate=""),d&&i.scaled&&(d.style.scale="")}let x=O.get(r);x&&(O.delete(r),clearTimeout(x.timer),e.deleteTexture(x.pic.tex));let b=m.get(r);b&&(m.delete(r),e.deleteTexture(b.back.tex),e.deleteTexture(b.front.tex))},wake:Fe,light:(r,i)=>{r.button===!0||i?.press?Ne(r,void 0,void 0,void 0,i?.on,i?.press===!0&&r.button!==!0,i?.brief):Ne(r,void 0,void 0,i?.on??Se(r)??void 0,void 0,!1,i?.brief)},lit:r=>(Me.get(r)?.glow.x??0)>.004||(Q.get(r)?.glow.x??0)>.004,drive:r=>(Le.add(r),Ve?At():Fe(),()=>{Le.delete(r)}),resolveColor:Ft}}function Wt(){return typeof window>"u"?null:(On===void 0&&(On=Xr()),On)}var kn,xe,sa,Or,Ua,Uo,lt,Jt,ke,zt,oa,Wa,gt,D,Vt,Qt,Ha,Nr,Cn,Na,Wr,Hr,On,Nn=cn(()=>{kn={amount:3.55,stack:3,select:.45,selectReach:1.6,selectSpread:1.2,selectLeave:.5,reach:1.65,spread:3,hold:.2,riseSpeed:60,fadeSpeed:5.5,spreadSpeed:5,cover:.9,coverUntil:.1,coverFadeSpeed:10,halo:.35},xe={line:1,band:.7,depth:.58,fall:1,soft:1,gain:1.8,dim:.65,under:.08,underFull:.24,reach:.55,reachMin:24,reachMax:96,near:.25,mid:.35,far:.4,bounce:.6,tint:1},sa={...kn,reach:.7,spread:.7,riseSpeed:24,coverUntil:.5},Or={hold:.05,riseSpeed:90,fadeSpeed:11,spreadSpeed:10},Ua={...kn,stack:3.5,hold:.5},Uo={...sa,stack:Ua.stack,hold:Ua.hold},lt={on:!0,strength:.3,strengthDark:.16,press:1,size:.9,sizeMin:36,sizeMax:180,rise:.24,riseBounce:.2,fade:.42},Jt={press:{omega:16,zeta:.6},hoverX:{omega:17,zeta:.42},hoverY:{omega:12,zeta:.34},dropletOut:{omega:5,zeta:.72},dropletIn:{omega:13,zeta:.7},budBody:{omega:9,zeta:.6},budOut:{omega:10.8,zeta:.75},budIn:{omega:31.46,zeta:1},slide:{omega:14,zeta:.75},drag:{omega:40,zeta:.999}},ke={on:!0,smallUntil:72,smallReach:4,smallReachPerPx:.15,reach:3,reachPerPx:.04,reachMax:10,resistance:.55,follow:.18,followPerPx:5e-4,release:.5,releaseBounce:.42,stretch:.5,stretchPerSpeed:7e-5,stretchPerDrift:5e-5,smallStretchMax:.2,stretchMax:.12,driftIn:12,driftOut:10},zt={on:!0,reach:1.2,reachMin:2,reachMax:6,light:.07,lightFade:1};oa=new WeakSet,Wa=`[data-glass-tempo=quick]{--glass-swap-time:.25s;--glass-swap-ease:cubic-bezier(0.23,1,0.32,1);--glass-letter-time:.25s;--glass-letter-ease:cubic-bezier(0.23,1,0.32,1)}
[data-glass-tempo=default]{--glass-swap-time:.38s;--glass-swap-ease:cubic-bezier(.2,.8,.2,1);--glass-letter-time:.4s;--glass-letter-ease:ease-out}`;gt=(t,e,n)=>t+(e-t)*n,D=(t,e=0,n=1)=>Math.max(e,Math.min(n,t)),Vt=(t,e,n)=>{let o=D((n-t)/(e-t));return o*o*(3-2*o)},Qt=(t,e,n)=>[gt(t[0],e[0],n),gt(t[1],e[1],n),gt(t[2],e[2],n)],Ha=t=>`rgb(${Math.round(t[0]*255)} ${Math.round(t[1]*255)} ${Math.round(t[2]*255)})`,Nr=t=>!!t&&t!=="transparent"&&!/rgba\(.*,\s*0\)$/.test(t)&&!/\/\s*0\)$/.test(t);Cn=120,Na=["uDrops[0]","uDrops[1]","uDrops[2]","uDrops[3]"],Wr=`#version 300 es
in vec2 a;
void main() { gl_Position = vec4(a, 0.0, 1.0); }
`,Hr=`#version 300 es
precision highp float;
uniform vec2 uSize, uCenter, uHalf, uLightDir;
uniform float uUnit, uDevicePx, uRadius, uBevel, uBodyX, uBand, uFieldRadius;
// The body's four corners, where they differ (GlassLens.corners): top left, top right, bottom
// right, bottom left. uCorners is their radius, uFieldCorners the radius the bend follows at each
// (as uRadius and uFieldRadius, which all four equal on every other glass).
uniform vec4 uCorners, uFieldCorners;
uniform vec3 uDrop;
// More droplets (GlassLens.droplets), four at most: centre, radius, bridge softness.
uniform vec4 uDrops[4];
uniform float uDropCount;
uniform vec4 uBlob;
uniform vec2 uBlobShape, uBlobNeck, uBlobFade;
uniform float uRim, uCaustic, uInner, uTopRefl, uTopBase, uRimWidth, uFresnel;
uniform float uShadow, uShadowSoft, uShadowOffset, uShadowFlush;
uniform float uLightMix, uEdgeClear;
uniform vec3 uSurface, uColor, uBorder;
uniform float uBorderWidth, uBorderAlpha;
// An outline (GlassLens.outline): its colour and opacity, and its width.
uniform vec4 uOutline;
uniform float uOutlineWidth;
uniform sampler2D uBack, uFront;
uniform float uTextured, uRefract, uMag, uDisp, uBlurCenter, uBlurEdge, uBlurShift, uFrost, uFrostBlur, uFrostMix;
uniform float uFrostEdge, uSaturation, uBendCurve, uEdgeBand;
uniform vec2 uRadial;
uniform vec4 uBezel;
uniform float uBezelShine;
uniform vec4 uGlow;
uniform vec2 uGlowHalo;
uniform float uGlowBlob;
uniform vec4 uLight;
uniform vec4 uBlobMat;
uniform vec4 uBlobLine;
uniform vec4 uBlobLook;
// The frost of large glass, worked out beforehand at a fraction of the size (FROST_PASS in the
// engine). uFrostPass.x: 0 = no such picture, the frost is worked out here as ever; 1 = this draw
// is that picture; 2 = this draw reads it. Then how many pixels one of its texels covers each
// way, and 1 / (that x the picture's size), to find a pixel in it.
uniform sampler2D uFrostPic;
uniform vec4 uFrostPass;
// How many halvings smaller the picture of the page was painted (BACK_SKIP in the engine): its
// mip levels are read that many lower.
uniform float uBackSkip;
uniform float uCssPx;
uniform sampler2D uAround;
uniform vec4 uAroundBox;
uniform float uAroundScale, uReach;
uniform vec4 uMirror, uSeen;
uniform vec2 uBounce;
uniform float uFall, uSoft;
uniform vec2 uUnder;
// The glass this one melts into (COHESION), up to four, in this glass's design units. uNear: centre
// (from the lens centre) and half size. uNearShape: corner radius, the radius its bend follows (as
// uFieldRadius), the bridge's softness, bevel. What the two share across the bridge: uNearTint
// (tint colour and how much of it covers clear glass, or the colour of tinted glass), uNearLine
// (rim line colour and opacity), uNearLook (bend, 1 = clear, rim line width, cursor light angle),
// uNearShade (shadow, its softness and offset, its design unit in this glass's), uNearMirror (as
// uMirror.z, uReach and uSoft, and how much it mirrors, \xD7 this glass's) and the light of a press,
// uNearGlow and uNearLight (as uGlow and uLight).
// uNearPair: 1 = that glass's canvas lies over this one's; how joined the two are (0 = apart, 1 =
// the bridge between them has some body: the light of a press on either fills both).
uniform float uNearCount;
uniform vec4 uNear[4], uNearShape[4], uNearTint[4], uNearLine[4], uNearLook[4], uNearShade[4], uNearMirror[4], uNearGlow[4], uNearLight[4];
uniform vec2 uNearPair[4];
// How far the light of a press runs into the glass it reaches before it has faded (\xD7 its half height).
uniform float uNearFade;
out vec4 outColor;

// design units -> texture uv (textures are uploaded flipped: top row at v = 1)
vec2 toUv(vec2 d) {
  vec2 q = d * uUnit;
  return clamp(vec2(q.x / uSize.x, 1.0 - q.y / uSize.y), vec2(0.0005), vec2(0.9995));
}
vec3 backdrop(vec2 st, float lod) {
  vec4 c = textureLod(uBack, st, max(lod - uBackSkip, 0.0));
  return c.rgb + (1.0 - c.a) * uSurface;
}
// What surrounds the glass (GlassLens.reflection), at a point of the canvas in design units and
// blurred over spread. Where the picture is empty, or there is none, it is the surface colour.
vec3 around(vec2 d, float spread) {
  vec2 st = clamp((d - uAroundBox.xy) / uAroundBox.zw, vec2(0.002), vec2(0.998));
  vec4 c = textureLod(uAround, vec2(st.x, 1.0 - st.y), log2(max(spread * uAroundScale, 1.0)));
  return c.rgb + (1.0 - c.a) * uSurface;
}
// Frosted glass: the backdrop under a gaussian blur of deviation sigma (design units),
// gathered from 32 taps on a golden-angle spiral out to 2.5 deviations. Each tap reads a
// mip about as wide as the gap between taps, so the frost stays smooth while the backdrop moves.
vec3 frosted(vec2 p, float sigma) {
  float lod = max(log2(sigma * 0.8 * uUnit) - 0.5, 0.0);
  vec3 sum = vec3(0.0);
  float total = 0.0;
  for (int i = 0; i < 32; i++) {
    float f = float(i) + 0.5;
    float r = sqrt(f / 32.0) * 2.5 * sigma;
    float a = f * 2.39996323;
    float w = exp(-0.5 * r * r / (sigma * sigma));
    sum += backdrop(toUv(p + r * vec2(cos(a), sin(a))), lod) * w;
    total += w;
  }
  return sum / total;
}
// The sharp bend: the backdrop at p pushed by bend, its colours split slightly.
vec3 bent(vec2 p, vec2 bend, float split, float lod) {
  return vec3(
    backdrop(toUv(p + bend * (1.0 + split)), lod).r,
    backdrop(toUv(p + bend), lod).g,
    backdrop(toUv(p + bend * (1.0 - split)), lod).b);
}
float roundRect(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
// The body: a rounded box with a radius of its own in each corner. (The four distances agree
// where the quadrants meet: away from a corner, a rounded box does not depend on its radius.)
float bodyRect(vec2 p, vec4 r) {
  return roundRect(p, uHalf, p.x < 0.0 ? (p.y < 0.0 ? r.x : r.w) : (p.y < 0.0 ? r.y : r.z));
}
float melt(float a, float b, float k) {
  float h = clamp(0.5 + 0.5 * (a - b) / k, 0.0, 1.0);
  return mix(a, b, h) - k * h * (1.0 - h);
}
// The glass shape: a pill body, smoothly unioned with a separating droplet.
float bodyShape(vec2 p) {
  float body = bodyRect(p - vec2(uBodyX, 0.0), uCorners);
  if (uDrop.y > 0.0) {
    float d = length(p - vec2(uDrop.x, 0.0)) - uDrop.y;
    float k = max(uDrop.z, 1e-3);
    float h = clamp(0.5 + 0.5 * (d - body) / k, 0.0, 1.0);
    body = mix(d, body, h) - k * h * (1.0 - h);
  }
  // A row of droplets: each melts into the body and the droplets before it, so they leave as a chain.
  for (int i = 0; i < 4; i++) {
    if (float(i) >= uDropCount) break;
    body = melt(length(p - uDrops[i].xy) - uDrops[i].z, body, max(uDrops[i].w, 1e-3));
  }
  return body;
}
// ...and with the optional second box (uBlobShape.y = its bridge softness, 0 = none).
float blobSoft(vec2 p) {
  float k = uBlobShape.y;
  if (uBlobNeck.y > 0.0) {
    float n = (p.x - uBlobNeck.x) / uBlobNeck.y;
    // A peaked falloff: as the softness drops, the bridge thins into a thread before it breaks.
    k *= exp(0.2 - sqrt(n * n + 0.04));
  }
  // On a small body the bridge belongs to the side that faces the second box: towards the far
  // edge the softness fades out (uBlobFade: how much, and how far in), or it raises a ridge there.
  if (uBlobFade.x > 0.0) {
    float back = smoothstep(-uHalf.y, -uHalf.y + 2.0 * uHalf.y * max(uBlobFade.y, 0.01), p.y * sign(uBlob.y));
    k *= mix(1.0, back, uBlobFade.x);
  }
  return max(k, 1e-3);
}
// The glass's own shape: the body, its droplet and its blob.
float selfShape(vec2 p) {
  float s = bodyShape(p);
  if (uBlobShape.y <= 0.0) return s;
  return melt(roundRect(p - uBlob.xy, uBlob.zw, uBlobShape.x), s, blobSoft(p));
}
// A glass this one melts into (COHESION): a rounded box.
float nearBox(int i, vec2 p) {
  return roundRect(p - uNear[i].xy, uNear[i].zw, uNearShape[i].x);
}
// The shape: its own, melted into every glass within reach.
float shape(vec2 p) {
  float s = selfShape(p);
  for (int i = 0; i < 4; i++) {
    if (float(i) >= uNearCount) break;
    s = melt(nearBox(i, p), s, max(uNearShape[i].z, 1e-3));
  }
  return s;
}
// What casts the drop shadow: the body alone once a blob has a glass of its own.
float caster(vec2 p) {
  return uBlobShape.y > 0.0 && uBlobLine.z > 0.5 ? bodyShape(p) : shape(p);
}
// The body with corners at least as round as the bend is deep (see uBand in main).
float field(vec2 p) {
  float f = bodyRect(p - vec2(uBodyX, 0.0), uFieldCorners);
  if (uBlobShape.y > 0.0) f = melt(roundRect(p - uBlob.xy, uBlob.zw, uBlobShape.x), f, blobSoft(p));
  for (int i = 0; i < 4; i++) {
    if (float(i) >= uNearCount) break;
    f = melt(roundRect(p - uNear[i].xy, uNear[i].zw, uNearShape[i].y), f, max(uNearShape[i].z, 1e-3));
  }
  return f;
}
// The reference darkens linear colour; on sRGB values the same factor is k^(1/2.2).
float dim(float k) { return pow(clamp(k, 0.0, 1.0), 1.0 / 2.2); }
vec3 dim(vec3 k) { return pow(clamp(k, 0.0, 1.0), vec3(1.0 / 2.2)); }
float height(vec2 p, float bevel) {
  float t = pow(clamp(-shape(p) / bevel, 0.0, 1.0), 1.0 / 1.4);
  return sqrt(1.0 - (1.0 - t) * (1.0 - t));
}
// Radial bend (the SVG card's): towards the centre, strongest at the rim, fading over the
// half size. uRadial is the full bend per axis (design units); uEdgeBand / 0.35 = bendDepth.
float radialRatio(float d) {
  return clamp(1.0 - abs(d) / (min(uHalf.x, uHalf.y) * uEdgeBand / 0.35), 0.0, 1.0);
}
// d = shape(q): the caller has it already.
vec2 radialBend(vec2 q, float d) {
  vec2 c = q - vec2(uBodyX, 0.0);
  float k = pow(radialRatio(d), uBendCurve) * smoothstep(1.5 * uCssPx, -0.5 * uCssPx, d);
  return -c / max(length(c), 1e-4) * k * uRadial;
}
// Frost after the bend: every tap is bent on its own, and taps outside the glass are left
// out (the SVG filter saw nothing beyond the card), so the rim keeps its colour.
vec3 frostedRadial(vec2 q, float dq, float sigma) {
  float lod = max(log2(sigma * 0.8 * uUnit) - 0.5, 0.0);
  vec3 sum = vec3(0.0);
  float total = 0.0;
  for (int i = 0; i < 32; i++) {
    float f = float(i) + 0.5;
    float r = sqrt(f / 32.0) * 2.5 * sigma;
    float a = f * 2.39996323;
    vec2 t = q + r * vec2(cos(a), sin(a));
    // One shape per tap: it masks the tap and bends it.
    float dt = shape(t);
    float w = exp(-0.5 * r * r / (sigma * sigma)) * step(dt, 0.0);
    sum += backdrop(toUv(uCenter + t + radialBend(t, dt)), lod) * w;
    total += w;
  }
  return total > 1e-4 ? sum / total : backdrop(toUv(uCenter + q + radialBend(q, dq)), lod);
}
// How much of the frost this deep in the glass is read from the picture (0 = worked out here).
// Within four of the picture's texels of the rim it is worked out in full: it changes too fast
// there for a smaller picture. The picture fades in over the inner half of that band.
float frostDeep(float d) {
  if (uFrostPass.x < 1.5) return 0.0;
  float band = 4.0 * uFrostPass.y * uDevicePx;
  return 1.0 - smoothstep(-band, -0.5 * band, d);
}
vec3 frostPicture() {
  return texture(uFrostPic, gl_FragCoord.xy * uFrostPass.zw).rgb;
}

void main() {
  // The frost's own pass draws one texel for every uFrostPass.y pixels each way, and a little
  // past the rim, so that a pixel on the rim finds its neighbours in the picture.
  bool pre = uFrostPass.x > 0.5 && uFrostPass.x < 1.5;
  vec2 fc = pre ? gl_FragCoord.xy * uFrostPass.y : gl_FragCoord.xy;
  float frostReach = pre ? 1.0 + 2.0 * uFrostPass.y * uDevicePx : 1.0;
  vec2 px = vec2(fc.x, uSize.y - fc.y);
  vec2 local = px / uUnit - uCenter;
  float dist = shape(local);

  // Melted into other glass (COHESION), both canvases draw one body: each its own side of the line
  // where the two glasses are as near (side: how much nearer the nearest neighbour is here). What
  // the look depends on is shared across the bridge: a neighbour takes r / (1 + \u03A3 r) of it, none
  // deep in this glass, half on that line, all of it deep in its own glass. Both canvases work out
  // the same values on the line, so it does not show. Without neighbours, each is this glass's own.
  float side = -1.0;
  float share = 1.0;
  float mine = dist;
  float nearTotal = 1.0;
  float nearT[4] = float[4](0.0, 0.0, 0.0, 0.0);
  float nearD[4] = float[4](0.0, 0.0, 0.0, 0.0);
  float scale = 1.0;
  float bevel = uBevel;
  float refract = uRefract;
  float blurShift = uBlurShift;
  float shadowAmount = uShadow;
  float shadowSoft = uShadowSoft;
  float shadowOffset = uShadowOffset;
  float ny = local.y / uHalf.y;
  float nx = (local.x - uBodyX) / uHalf.x;
  float ly = local.y;
  vec2 lightDir = uLightDir;
  vec3 lineColor = uBorder;
  float lineAlpha = step(1e-4, uBorderWidth) * uBorderAlpha;
  float lineWidth = uBorderWidth;
  vec3 mirrorShape = vec3(uMirror.z, uReach, uSoft);
  float glowNear = 0.0;
  float lightNear = 0.0;
  float ownLight = 1.0;
  if (uNearCount > 0.0) {
    mine = selfShape(local);
    float nearest = 1e9;
    float sumScale = 1.0;
    float sumBevel = uBevel;
    float sumRefract = uRefract;
    vec3 sumShadow = vec3(uShadow, uShadowSoft, uShadowOffset);
    vec3 sumPlace = vec3(ny, nx, ly);
    vec2 sumDir = uLightDir;
    vec3 sumLine = uBorder * lineAlpha;
    float sumAlpha = lineAlpha;
    float sumWidth = uBorderWidth * lineAlpha;
    vec3 sumMirror = mirrorShape;
    float apartAll = 0.0;
    float glowJoined = 0.0;
    float lightJoined = 0.0;
    for (int i = 0; i < 4; i++) {
      if (float(i) >= uNearCount) break;
      float d = nearBox(i, local);
      nearD[i] = d;
      nearest = min(nearest, d);
      // How far this point has gone over to the neighbour: 0 to 1 across the bridge's softness.
      float t = clamp(0.5 + (mine - d) / max(uNearShape[i].z, 1e-3), 0.0, 1.0);
      nearT[i] = t;
      float r = t / max(1.0 - t, 1e-4);
      nearTotal += r;
      vec4 n = uNear[i];
      sumScale += r * uNearShade[i].w;
      sumBevel += r * uNearShape[i].w;
      sumRefract += r * uNearLook[i].x;
      sumShadow += r * uNearShade[i].xyz;
      sumPlace += r * vec3((local.y - n.y) / n.w, (local.x - n.x) / n.z, local.y - n.y);
      sumDir += r * vec2(cos(uNearLook[i].w), sin(uNearLook[i].w));
      float a = uNearLine[i].w;
      sumLine += r * a * uNearLine[i].rgb;
      sumAlpha += r * a;
      sumWidth += r * a * uNearLook[i].z;
      sumMirror += r * uNearMirror[i].xyz;
      // The light of a press on either glass: shared like the rest while they are apart, and all of
      // it everywhere once they are joined, so it runs on through the whole body.
      // ...fading as it goes deeper into this glass from the line between them, as a reflection would.
      float join = uNearPair[i].y * exp(-max(d - mine, 0.0) / max(uHalf.y * uNearFade, 0.5));
      float apart = r * (1.0 - join);
      apartAll += apart;
      vec2 gd = (local - uNearGlow[i].xy) / max(uNearGlow[i].z, 1.0);
      float glow = uNearGlow[i].w * exp(-dot(gd, gd));
      float light = uNearLight[i].w * max(1.0 - length(local - uNearLight[i].xy) / max(uNearLight[i].z, 1e-3), 0.0);
      glowNear += apart * glow;
      lightNear += apart * light;
      glowJoined += join * glow;
      lightJoined += join * light;
    }
    side = mine - nearest;
    share = clamp(0.5 - side / (4.0 * uDevicePx), 0.0, 1.0);
    // Lengths built into the look (in design units) follow the shared design unit.
    scale = sumScale / nearTotal;
    bevel = sumBevel / nearTotal;
    refract = sumRefract / nearTotal;
    blurShift = uBlurShift + log2(max(scale, 1e-3));
    shadowAmount = sumShadow.x / nearTotal;
    shadowSoft = sumShadow.y / nearTotal;
    shadowOffset = sumShadow.z / nearTotal;
    ny = sumPlace.x / nearTotal;
    nx = sumPlace.y / nearTotal;
    ly = sumPlace.z / nearTotal;
    if (dot(sumDir, sumDir) > 1e-6) lightDir = normalize(sumDir);
    lineAlpha = sumAlpha / nearTotal;
    if (sumAlpha > 1e-4) {
      lineColor = sumLine / sumAlpha;
      lineWidth = sumWidth / sumAlpha;
    }
    mirrorShape = sumMirror / nearTotal;
    glowNear = glowNear / nearTotal + glowJoined;
    lightNear = lightNear / nearTotal + lightJoined;
    ownLight = 1.0 - apartAll / nearTotal;
  }

  // Drop shadow: tight + ambient, kept near the glass, faded before the canvas edge.
  float vFade = smoothstep(-0.1, 0.9, ny) * 0.92 + 0.08;
  // (uShadowFlush: the shadow is whole from the edge on, with no lighter band between it and the glass.)
  float outside = mix(smoothstep(-4.0 * scale, 14.0 * scale, dist), 1.0, uShadowFlush);
  float near = 1.0 - smoothstep(-6.0 * scale, shadowSoft, caster(local - vec2(0.0, shadowOffset)));
  float far = 1.0 - smoothstep(-10.0 * scale, shadowSoft * 1.5, caster(local - vec2(0.0, shadowOffset * 1.6)));
  float border = min(min(px.x, px.y), min(uSize.x - px.x, uSize.y - px.y));
  float sh = clamp((near + far) * shadowAmount * vFade * outside, 0.0, 0.85) * smoothstep(0.0, 14.0, border);
  vec4 outsideCol = vec4(0.0, 0.0, 0.0, 1.0 - dim(1.0 - sh));

  // Glow (see below): its strength here. It stays inside the glass unless a halo is asked for
  // (uGlowHalo: 1 = around the body, 2 = around the blob; and how much).
  float glowAt = 0.0;
  if (uGlow.w > 0.0) {
    vec2 gd = (local - uGlow.xy) / max(uGlow.z, 1.0);
    glowAt = uGlow.w * exp(-dot(gd, gd));
    if (uGlowHalo.x > 0.5) {
      // Past that edge it brightens the page the same way: the page's own colour at its
      // brightest, laid over just thick enough to lift the surface colour to L^(1 / (1 + halo)).
      float edgeDist = uGlowHalo.x > 1.5 ? roundRect(local - uBlob.xy, uBlob.zw, uBlobShape.x) : bodyRect(local - vec2(uBodyX, 0.0), uCorners);
      float halo = glowAt * uGlowHalo.y * exp(-max(edgeDist, 0.0) / 28.0) * smoothstep(0.0, 14.0, border);
      float pageL = max(dot(uSurface, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
      float pageMax = max(max(uSurface.r, uSurface.g), uSurface.b);
      float cover = clamp((pow(pageL, 1.0 / (1.0 + halo)) / pageL - 1.0) * pageMax / max(1.0 - pageMax, 1e-3), 0.0, 1.0);
      outsideCol = vec4(uSurface / max(pageMax, 1e-3) * cover, cover + outsideCol.a * (1.0 - cover));
    }
  }

  // Outside the glass the shadow (and the halo) is the whole pixel: about half of every canvas
  // stops here, before the bevel, the bend and the light are worked out.
  float aa = max(fwidth(dist), 1e-4);
  float mask = 1.0 - smoothstep(-aa, aa, dist);
  // Past the line, the neighbour's own canvas draws the body: here only this glass's share of the
  // shadow the two cast together. Along the line the two canvases cross-fade over a few px: the
  // one beneath draws its glass a little past the line, and the one above fades in over it, so
  // what little the two pictures differ by (each blurs its own picture of the page) does not show
  // as a line. cover: how much of the glass this canvas draws here.
  float cover = 1.0;
  if (uNearCount > 0.0) {
    outsideCol *= share;
    float fade = 4.0 * uCssPx;
    for (int i = 0; i < 4; i++) {
      if (float(i) >= uNearCount) break;
      float s = mine - nearD[i];
      if (uNearPair[i].x > 0.5) cover *= step(s, fade + 2.0 * uDevicePx);
      else cover *= smoothstep(fade, -fade, s);
    }
    if (cover <= 0.0 && !pre) {
      outColor = outsideCol * (1.0 - mask);
      return;
    }
  }
  if (mask <= 0.0 && !pre) {
    outColor = outsideCol;
    return;
  }

  // The lighting belongs to the body. A melted blob takes none of it (no reflection, inner
  // shading, rim light or caustic): its face stays flat, and the light fades out where it begins.
  float lit = 1.0;
  if (uBlobShape.y > 0.0) lit = 1.0 - smoothstep(-2.0, 8.0, bodyRect(local - vec2(uBodyX, 0.0), uCorners));
  // A blob with a glass of its own: its tint, frost and bend take over where the light leaves.
  float own = (1.0 - lit) * uBlobLine.z;
  float frostCover = mix(uFrost, uBlobMat.x, own);
  float frostBlur = mix(uFrostBlur, uBlobMat.y, own);
  float bendCurve = mix(uBendCurve, uBlobMat.z, own);
  float edgeBand = mix(uEdgeBand, uBlobMat.w, own);

  // Surface normal from the bevel height field.
  float e = 1.25 * scale;
  float h = height(local, bevel);
  vec2 grad = vec2(height(local + vec2(e, 0.0), bevel) - h, height(local + vec2(0.0, e), bevel) - h) / e;
  vec3 normal = normalize(vec3(-grad * 42.0 * scale, 1.0));
  float depth = clamp(1.0 - h, 0.0, 1.0);
  float edge = 1.0 - smoothstep(0.0, bevel * edgeBand, -dist);
  vec2 dir = normalize(vec2(shape(local + vec2(e, 0.0)) - dist, shape(local + vec2(0.0, e)) - dist) + 1e-6);

  vec3 glass;
  if (uTextured > 0.5 && uBezel.x > 0.0) {
    // Bezel bend (Glisse's optics, MIT). uBezel: the bevel's width, the pull at the very edge
    // (design units), the zoom, and how far apart the colours are read along the pull.
    // The way in from the rim turns smoothly round each corner: that of a shape whose corners
    // are at least as round as the bevel is wide (the field; see uFieldRadius).
    float fd = field(local);
    vec2 way = normalize(vec2(field(local + vec2(e, 0.0)) - fd, field(local + vec2(0.0, e)) - fd) + 1e-6);
    float x = clamp(-dist / uBezel.x, 0.0, 1.0);
    float pull = uBezel.y * (1.0 - sqrt((2.0 - x) * x));
    vec2 middle = uCenter + vec2(uBodyX, 0.0);
    vec2 base = middle + (local - vec2(uBodyX, 0.0)) / uBezel.z - way * pull;
    vec2 spread = way * pull * uBezel.w;
    // (Read apart by under a fifth of a device px, the colours are one reading.)
    bool split = dot(spread, spread) * uUnit * uUnit >= 0.04;
    if (frostBlur > 0.0 && dist < frostReach) {
      // Frosted: each colour gathers its own patch, where the weight of its readings lies.
      // (Deep in large glass it is read from the frost's own picture, as on every other bend.)
      float deep = frostDeep(dist);
      vec3 frost = deep > 0.0 ? frostPicture() : vec3(0.0);
      if (deep < 1.0) {
        vec3 here = split
          ? vec3(frosted(base + spread * 0.7778, frostBlur).r, frosted(base, frostBlur).g, frosted(base - spread * 0.7778, frostBlur).b)
          : frosted(base, frostBlur);
        frost = mix(here, frost, deep);
      }
      if (pre) {
        outColor = vec4(frost, 1.0);
        return;
      }
      glass = frost;
    } else if (split) {
      // Seven readings along the bend: red weighted to the far end, blue to the near, green
      // between, each as soft as the readings are apart, so the colours run into each other.
      float wide = max(log2(max(length(spread) * uUnit / 3.0, 1.0)), 0.0);
      vec3 a = backdrop(toUv(base + spread), wide);
      vec3 b = backdrop(toUv(base + spread * 0.6667), wide);
      vec3 c = backdrop(toUv(base + spread * 0.3333), wide);
      vec3 d = backdrop(toUv(base), wide);
      vec3 f = backdrop(toUv(base - spread * 0.3333), wide);
      vec3 g = backdrop(toUv(base - spread * 0.6667), wide);
      vec3 k = backdrop(toUv(base - spread), wide);
      glass = vec3(
        (a.r + b.r * 0.6667 + c.r * 0.3333) * 0.5,
        (b.g * 0.3333 + c.g * 0.6667 + d.g + f.g * 0.6667 + g.g * 0.3333) / 3.0,
        (f.b * 0.3333 + g.b * 0.6667 + k.b) * 0.5);
    } else {
      glass = backdrop(toUv(base), 0.0);
    }
    if (uSaturation != 1.0) glass = max(mix(vec3(dot(glass, vec3(0.2126, 0.7152, 0.0722))), glass, uSaturation), 0.0);
  } else if (uTextured > 0.5 && (uRadial.x > 0.0 || uRadial.y > 0.0)) {
    // Radial bend, then frost: the old SVG card's rim.
    float ratio = radialRatio(dist);
    float sharpLod = max(uBlurShift, 0.0);
    if (uFrostBlur > 0.0 && dist < frostReach) {
      float deep = frostDeep(dist);
      vec3 frost = deep > 0.0 ? frostPicture() : vec3(0.0);
      if (deep < 1.0) frost = mix(frostedRadial(local, dist, uFrostBlur * mix(1.0, uFrostEdge, pow(ratio, 1.3))), frost, deep);
      if (pre) {
        outColor = vec4(frost, 1.0);
        return;
      }
      glass = uFrostMix < 1.0 ? mix(bent(uCenter + local, radialBend(local, dist), uDisp * 0.35, sharpLod), frost, uFrostMix) : frost;
    } else {
      glass = bent(uCenter + local, radialBend(local, dist), uDisp * 0.35, sharpLod);
    }
    if (uSaturation != 1.0) glass = max(mix(vec3(dot(glass, vec3(0.2126, 0.7152, 0.0722))), glass, uSaturation), 0.0);
  } else if (uTextured > 0.5) {
    // Refraction: magnify the middle, bend inwards at the rim, split colours slightly.
    // A lens with square corners (uBand > 0) bends deeper than its corner radius. The
    // bend then follows a shape whose corners are at least that round: on the real
    // shape its direction would break along the diagonals. Mask and light keep the real shape.
    float bendEdge = edge;
    vec2 bendDir = dir;
    if (uBand > 0.0) {
      float fd = field(local);
      bendDir = normalize(vec2(field(local + vec2(e, 0.0)) - fd, field(local + vec2(0.0, e)) - fd) + 1e-6);
      bendEdge = 1.0 - smoothstep(0.0, uBand, -fd);
    }
    vec2 magnified = local / (uMag * h + 1.0);
    vec2 bend = -bendDir * refract * pow(bendEdge, bendCurve);
    float split = uDisp * 0.35 * (1.0 - own);
    float lod = max(mix(uBlurCenter, uBlurEdge, pow(bendEdge, 1.3)) + blurShift, 0.0);
    vec2 at = uCenter + magnified;
    if (frostBlur > 0.0 && dist < frostReach) {
      // Frosted (inside the glass only: outside, nothing of it shows). The frost hides the
      // colour split, so one bent point is enough; uFrostMix lets the sharp bend show through.
      float deep = frostDeep(dist);
      vec3 frost = deep > 0.0 ? frostPicture() : vec3(0.0);
      if (deep < 1.0) frost = mix(frosted(at + bend, frostBlur * mix(1.0, uFrostEdge, pow(bendEdge, 1.3))), frost, deep);
      if (pre) {
        outColor = vec4(frost, 1.0);
        return;
      }
      glass = uFrostMix < 1.0 ? mix(bent(at, bend, split, lod), frost, uFrostMix) : frost;
    } else {
      glass = bent(at, bend, split, lod);
    }
    // Vibrancy: what shows through, more (or less) saturated; a blob's own glass has its own.
    float vivid = mix(uSaturation, uBlobLook.w, own);
    if (vivid != 1.0) glass = max(mix(vec3(dot(glass, vec3(0.2126, 0.7152, 0.0722))), glass, vivid), 0.0);
  } else {
    // Tinted glass: its own colour in the middle, thinning towards the rim.
    glass = mix(uSurface, uColor, 1.0 - edge * uEdgeClear);
  }

  // (The frost's own pass ends here: where there is no frost, its picture is empty.)
  if (pre) {
    outColor = vec4(0.0);
    return;
  }

  // Top reflection.
  float top = ((1.0 - smoothstep(-0.05, 0.75, ny)) * (1.0 - nx * 0.12) * uTopRefl * 0.6 + uTopBase) * lit;
  vec3 topDim = dim(1.0 - vec3(1.0, 1.0, 0.72) * top);
  glass *= topDim;
  vec3 seenThrough = glass;

  // Frosted resting state: a still lens is the flat highlight colour.
  glass = mix(glass, mix(uColor, uBlobLook.rgb, own), frostCover * step(0.5, uTextured));
  // Melted into a neighbour (COHESION), the glass turns into that one's tint or colour across the
  // bridge. Clear glass beside tinted turns all the way by the line, for the tinted side cannot
  // draw what lies behind: that one keeps its own look, and the clear side meets it there.
  float mirrorShare = 1.0;
  if (uNearCount > 0.0) {
    vec3 sumLook = glass;
    float sumW = 1.0;
    float sumMirrors = 1.0;
    for (int i = 0; i < 4; i++) {
      if (float(i) >= uNearCount) break;
      bool clearNear = uNearLook[i].y > 0.5;
      float t = clearNear == (uTextured > 0.5) ? nearT[i] : (clearNear ? 0.0 : min(1.0, 2.0 * nearT[i]));
      float w = t / max(1.0 - t, 1e-4);
      vec3 look = clearNear ? mix(seenThrough, uNearTint[i].rgb, uNearTint[i].a) : mix(uSurface, uNearTint[i].rgb, 1.0 - edge * uEdgeClear) * topDim;
      sumLook += w * look;
      sumW += w;
      sumMirrors += w * uNearMirror[i].w;
    }
    glass = sumLook / sumW;
    // What it mirrors is shared the same way: towards tinted glass, which mirrors nothing, it fades
    // out. Each canvas mirrors its own picture of the surroundings, so the mirror fades out across
    // the bridge too, to nothing on the line: the middle of one body mirrors nothing anyway.
    mirrorShare = sumMirrors / sumW;
    for (int i = 0; i < 4; i++) {
      if (float(i) >= uNearCount) break;
      mirrorShare *= 1.0 - 4.0 * nearT[i] * (1.0 - nearT[i]);
    }
  }

  // Inner shading: just inside the rim, a wide band on the left, a deep ring.
  float up = clamp(-dir.y, 0.0, 1.0);
  float right = clamp(dir.x, 0.0, 1.0);
  float left = clamp(-dir.x, 0.0, 1.0);
  float down = clamp(dir.y, 0.0, 1.0);
  float inner = uInner * lit;
  float innerBand = smoothstep(bevel * -0.19, bevel * -0.024, dist);
  glass *= dim(1.0 - innerBand * (up + left * 0.6 + right * 0.3 + down * 0.15) * inner * 2.2);
  float deepBand = smoothstep(bevel * -0.73, bevel * -0.13, dist);
  glass *= dim(1.0 - deepBand * left * inner * 2.0);
  float hx = (dist + bevel * 0.45) / (bevel * 0.26);
  float ring = exp(-hx * hx);
  glass *= dim(1.0 - ring * (right * 0.9 + up * 0.5 + left * 0.4 + down * 0.3) * inner * 1.5);

  // Rim light + fresnel; leans a little towards the cursor when there is one.
  float fresnel = pow(clamp(1.0 - normal.z, 0.0, 1.0), 6.0);
  float rimW = max(uDevicePx * 1.1, scale) * uRimWidth;
  float rimLine = 1.0 - smoothstep(0.0, rimW * 1.6, abs(dist + rimW * 1.8));
  float fall = exp(-(ly / (30.0 * scale)) * (ly / (30.0 * scale)));
  float studio = right * right * fall * 0.9 + down * down * 0.2 + left * left * 0.55;
  float lightCos = dot(dir, lightDir);
  float facing = clamp(lightCos, 0.0, 1.0);
  float away = clamp(-lightCos, 0.0, 1.0);
  float aimed = facing * facing * 0.9 + away * away * 0.55;
  float lean = uLightMix * 0.4;
  float rimDir = mix(studio, aimed, lean);
  float front = mix(right, facing, lean);
  float back = mix(left, away, lean);
  // What this point of the glass mirrors. The bevel is a curved mirror: its very edge looks far
  // out, the way the rim faces there, and the look shortens with depth, down to nothing at the
  // band's inner end (uMirror.z). So a neighbour's picture is squeezed into the rim, deepest
  // where it is nearest and thinner as the rim turns away from it: a crescent on a round glass,
  // on a pill a band that tapers round the ends. Each point gathers a soft patch of the
  // surroundings (uSoft wide) at three places along its look, so the picture has no hard edge.
  // What the glass lies on is gathered the same way on the rim's inner side, as far in as the
  // look goes out (no further than the glass's shorter half): the mirror shows what differs from
  // that, so a picture the glass lies on is not taken for a neighbour. It counts once it differs
  // from the page's surface by more than a neighbour's colour can reach in through those soft
  // patches (uUnder: from where, and where in full): on a plain page it is the surface itself.
  float into = clamp(-dist / mirrorShape.x, 0.0, 1.0);
  float look = mirrorShape.y * (1.0 - into);
  vec2 rimAt = uCenter + local - dir * dist;
  vec2 across = vec2(-dir.y, dir.x) * mirrorShape.z * 0.7;
  bool mirrors = uMirror.x + uMirror.y > 0.0 && into < 1.0;
  float inside = min(uHalf.x, uHalf.y);
  vec3 seen = vec3(0.0);
  vec3 under = mirrors ? vec3(0.0) : uSurface;
  for (int i = 0; i < 3; i++) {
    float ahead = look * (0.4 + 0.3 * float(i));
    vec2 at = rimAt + dir * ahead;
    seen += (around(at, mirrorShape.z) * 0.4 + around(at + across, mirrorShape.z) * 0.3 + around(at - across, mirrorShape.z) * 0.3) * uSeen[i];
    if (mirrors) {
      vec2 below = rimAt - dir * min(ahead, inside);
      under += (around(below, mirrorShape.z) * 0.4 + around(below + across, mirrorShape.z) * 0.3 + around(below - across, mirrorShape.z) * 0.3) * uSeen[i];
    }
  }
  vec3 lies = abs(under - uSurface);
  under = mix(uSurface, under, smoothstep(uUnder.x, uUnder.y, max(max(lies.r, lies.g), lies.b)));
  // The light is white where it lands; the far side and the bottom are lit by what bounces back
  // from the surroundings, and take their colour (white from anything dark or grey).
  float seenMax = max(max(seen.r, seen.g), seen.b);
  vec3 bounce = mix(vec3(1.0), seen / max(seenMax, 1e-3), smoothstep(0.08, 0.5, seenMax) * uBounce.y);
  vec3 rimCol = mix(vec3(1.0), bounce, down * 0.6);
  rimCol = mix(rimCol, bounce * uBounce.x, back * 0.85);
  glass += rimCol * (rimLine * rimDir * uRim + fresnel * front * uFresnel * step(0.001, uRim)) * lit;

  // Reflection: the rim mirrors what differs from what the glass lies on (the page's surface, or
  // the picture under it). A neighbour of another colour shows on the rim that faces it; a darker
  // one dims it a little. What lies under the glass itself shows through it and is mirrored
  // nowhere: the tint covers the glass to its edge.
  // (uMirror: on the line, in the band inside it, that band's depth, the dimming. uSeen.w: the gain.)
  // much: how far what is seen differs from what is under; hue: that difference at full strength.
  vec3 differs = (seen - under) * uSeen.w;
  float much = max(max(abs(differs.r), abs(differs.g)), abs(differs.b));
  vec3 hue = differs / max(much, 1e-4);
  much = min(much, 1.0);
  // On the rim it is the rim light's own line, no thicker; the band begins inside that line.
  float band = pow(1.0 - into, uFall) * uMirror.y * smoothstep(0.0, rimW * 1.8, -dist);
  float mirror = min(lit * max(rimLine * uMirror.x, band), 1.0) * much * mirrorShare;
  // What it lacks of the colour under the glass is taken out of the glass; then the glass is
  // lifted towards the neighbour's colour: dark glass mirrors it on any page.
  glass *= 1.0 - max(-hue, 0.0) * mirror * uMirror.w;
  glass += max(clamp(under + hue, 0.0, 1.0) - glass, 0.0) * mirror;

  // Glow: light let in at one point, fading smoothly with distance. It brightens whatever glass
  // is near, evenly from the middle to the rim, a melted blob included (the halo is above),
  // unless the light is kept to the body (uGlowBlob: how much of it the blob takes).
  // Melted, the light of a press on a neighbour runs on into this side of the bridge.
  float glassL = max(dot(glass, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
  float glowHere = glowAt * mix(uGlowBlob, 1.0, lit);
  if (uNearCount > 0.0) glowHere = glowHere * ownLight + glowNear;
  glass *= pow(glassL, 1.0 / (1.0 + glowHere)) / glassL;

  // Pointer light (LIGHT): white laid over the glass, strongest where the press landed and falling
  // off evenly to nothing at its radius. (uLight: its centre, its radius, how white.)
  float white = uLight.w > 0.0 ? uLight.w * max(1.0 - length(local - uLight.xy) / max(uLight.z, 1e-3), 0.0) : 0.0;
  if (uNearCount > 0.0) white = white * ownLight + lightNear;
  if (white > 0.0) glass = mix(glass, vec3(1.0), min(white, 1.0));

  // Caustic: warm light gathering inside the bottom edge.
  glass += vec3(1.0, 0.92, 0.86) * smoothstep(0.72, 0.98, depth) * down * uCaustic * lit;

  // Bordered body (outline buttons): a flat line just inside the edge.
  glass = mix(glass, lineColor, smoothstep(-lineWidth - aa, -lineWidth + aa, dist) * lineAlpha);
  // An outline on the very edge, over that line: what is left of the line shows just inside it.
  if (uOutlineWidth > 0.0) glass = mix(glass, uOutline.rgb, smoothstep(-uOutlineWidth - aa, -uOutlineWidth + aa, dist) * uOutline.a);
  // The light on a bezel's rim (Glisse's, as iOS draws it): a line brightest at the very edge
  // and gone 1.22px in, slightly bowed. A light from the upper left lights the left side and the
  // top, its echo the right side and the bottom; it fades out over the corners between and is a
  // little wider on the two it faces.
  if (uBezelShine > 0.0) {
    float toLight = abs(dir.x + dir.y);
    float along = max(-dist, 0.0) / (1.22 * uCssPx * sqrt(max(1.0, toLight)));
    if (along < 1.0) glass = mix(glass, vec3(1.0), uBezelShine * pow(min(1.0, toLight), 1.5) * (1.0 - pow(along, 1.5)));
  }
  // ...and the line of a blob with its own glass, in its own shade.
  glass = mix(glass, vec3(uBlobLine.w), smoothstep(-uBlobLine.x - aa, -uBlobLine.x + aa, dist) * uBlobLine.y * own);
  vec4 col = mix(outsideCol, vec4(clamp(glass, 0.0, 1.0), 1.0), mask * cover);
  // Front layer (selected labels) sits on the frosted pill and fades as the lens clears.
  vec4 fg = texture(uFront, gl_FragCoord.xy / uSize) * mask * cover * uFrost * step(0.5, uTextured);
  outColor = fg + col * (1.0 - fg.a);
}
`});function Yr(t,e,n,o){let a=u=>u*t*Math.exp(-u/n)+e*Math.exp(-2*u/n);if(t*n/Math.E+e*Math.exp(-96/n)<Wn)return 0;if(a(o)>=Wn)return o;let s=Math.min(n,o);if(a(s)<Wn)return s;let h=o;for(let u=0;u<24;u++){let l=(s+h)/2;a(l)>=Wn?s=l:h=l}return h}function qa(){if(pn!==void 0)return pn;pn=null;let t=document.createElement("canvas"),e=t.getContext("webgl2",{alpha:!0,premultipliedAlpha:!0,antialias:!1}),n=document.createElement("canvas"),o=n.getContext("2d");if(!e||!o)return null;let a=(p,f)=>{let M=e.createShader(p);return M?(e.shaderSource(M,f),e.compileShader(M),M):null},s=a(e.VERTEX_SHADER,$r),h=a(e.FRAGMENT_SHADER,Vr),u=e.createProgram();if(!s||!h||!u)return null;if(e.attachShader(u,s),e.attachShader(u,h),e.linkProgram(u),!e.getProgramParameter(u,e.LINK_STATUS)){for(let p of[s,h])e.getShaderParameter(p,e.COMPILE_STATUS)||console.warn("[liquid-glass] gather shader failed to compile",e.getShaderInfoLog(p));return null}e.useProgram(u),e.bindBuffer(e.ARRAY_BUFFER,e.createBuffer()),e.bufferData(e.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),e.STATIC_DRAW);let l=e.getAttribLocation(u,"aPos");e.enableVertexAttribArray(l),e.vertexAttribPointer(l,2,e.FLOAT,!1,0,0),e.uniform1i(e.getUniformLocation(u,"uPage"),0);let c={};for(let p of["uRes","uDpr","uO","uSpan","uReach","uScale","uGather","uHaze","uFront","uWidth","uRing","uLean","uWave","uSplit","uKeep","uKeepR"])c[p]=e.getUniformLocation(u,p);return t.setAttribute("aria-hidden","true"),t.setAttribute("data-glass-skip",""),t.setAttribute("data-glass-gather",""),t.style.cssText="position:fixed;z-index:2147482999;pointer-events:none;margin:0",t.addEventListener("webglcontextlost",()=>{en?.end(),pn=null}),pn={canvas:t,gl:e,at:c,tex:null,tw:0,th:0,picture:n,ctx:o},pn}function ua(t,e,n,o){if(!Kr())return null;let a=Wt(),s=qa();if(!a||!s)return null;let{canvas:h,gl:u,at:l,picture:c,ctx:p}=s,f=Math.max(120,e.span??Ae.span),M=f*Ae.reach,S=Math.max(0,Math.floor(t.x-M)),R=Math.max(0,Math.ceil(e.above??0),Math.floor(t.y-M)),L=Math.min(innerWidth,Math.ceil(t.x+M)),G=Math.min(innerHeight,Math.ceil(t.y+M)),B=L-S,E=G-R;if(B<8||E<8)return null;let y=Math.min(2,devicePixelRatio||1),T=en?.gather??0;en?.end();let m=w=>w.hasAttribute("data-glass-skip")||!!e.skip?.(w),F=!1,U=()=>{F=!1,p.setTransform(y,0,0,y,0,0),p.fillStyle=mn(document.body),p.fillRect(0,0,B,E),Zt(p,document.body,{origin:{left:S,top:R},region:{left:S,top:R,right:L,bottom:G},skip:m,onStale:()=>{F=!0}}),u.texSubImage2D(u.TEXTURE_2D,0,0,0,u.RGBA,u.UNSIGNED_BYTE,c),u.generateMipmap(u.TEXTURE_2D)},O=()=>document.getAnimations().some(w=>{if(w.playState!=="running")return!1;let le=w.effect?.target;if(!le)return!1;for(let se=le;se;se=se.parentElement)if(m(se))return!1;let j=le.getBoundingClientRect();return j.width>0&&j.height>0&&j.right>S&&j.left<L&&j.bottom>R&&j.top<G});c.width=Math.round(B*y),c.height=Math.round(E*y),h.width=c.width,h.height=c.height,h.style.left=`${S}px`,h.style.top=`${R}px`,h.style.width=`${B}px`,h.style.height=`${E}px`,u.viewport(0,0,h.width,h.height),u.activeTexture(u.TEXTURE0),!s.tex||s.tw!==c.width||s.th!==c.height?(s.tex&&u.deleteTexture(s.tex),s.tex=u.createTexture(),u.bindTexture(u.TEXTURE_2D,s.tex),u.texParameteri(u.TEXTURE_2D,u.TEXTURE_WRAP_S,u.CLAMP_TO_EDGE),u.texParameteri(u.TEXTURE_2D,u.TEXTURE_WRAP_T,u.CLAMP_TO_EDGE),u.texParameteri(u.TEXTURE_2D,u.TEXTURE_MAG_FILTER,u.LINEAR),u.texParameteri(u.TEXTURE_2D,u.TEXTURE_MIN_FILTER,u.LINEAR_MIPMAP_LINEAR),u.texStorage2D(u.TEXTURE_2D,Math.floor(Math.log2(Math.max(c.width,c.height)))+1,u.RGBA8,c.width,c.height),s.tw=c.width,s.th=c.height):u.bindTexture(u.TEXTURE_2D,s.tex),U();let q=performance.now(),ee=D(f/600,.25,1),ue=.5*M/Math.sqrt(Ae.tight);u.uniform2f(l.uRes,B,E),u.uniform1f(l.uDpr,y),u.uniform2f(l.uO,t.x-S,t.y-R),u.uniform1f(l.uSpan,f),u.uniform1f(l.uReach,M),u.uniform1f(l.uScale,ee),u.uniform1f(l.uWidth,ue);let _=Ae.pull,K=Ae.falloff*f,he=(e.haze??Ae.haze)*ee;u.uniform2f(l.uLean,_,Ae.falloff),u.uniform4f(l.uWave,e.haze??Ae.haze,Ae.crest,Ae.trough,Ae.wake),u.uniform1f(l.uSplit,Ae.split);let Z=e.keep&&parseFloat(getComputedStyle(e.keep).borderTopLeftRadius)||0,H="",ce=()=>{let w=e.keep?.getBoundingClientRect(),le=w?`${w.left},${w.top},${w.width},${w.height}`:"";!w||le===H||(H=le,u.uniform4f(l.uKeep,w.left+w.width/2-S,w.top+w.height/2-R,w.width/2,w.height/2),u.uniform1f(l.uKeepR,Math.min(w.width/2,w.height/2,Z)))};u.uniform4f(l.uKeep,0,0,0,0),u.uniform1f(l.uKeepR,0),ce();let be=performance.now(),X=!1,re=()=>{},me=()=>{X||(X=!0,re(),removeEventListener("scroll",ze,{capture:!0}),removeEventListener("resize",me),h.remove(),en===I&&(en=null))},ze=()=>{o?.()||me()},I={end:me,gather:T};en=I;let oe=!0,pe=()=>{if(X)return!1;let w=performance.now();o?.()||(F?U():w-q>=qr&&(q=w,O()&&U())),e.keep?.isConnected&&!o?.()&&ce();let le=n(w-be,T,M);if(!le)return me(),!1;I.gather=le.gather;let j=le.ring>0?M:Yr(Math.abs(le.gather)*_,Math.abs(le.haze)*he,K,M);if(j<=0)return oe||(oe=!0,u.clearColor(0,0,0,0),u.clear(u.COLOR_BUFFER_BIT)),!0;oe=!1,u.uniform1f(l.uGather,le.gather),u.uniform1f(l.uHaze,le.haze),u.uniform1f(l.uFront,le.front),u.uniform1f(l.uRing,le.ring),u.clearColor(0,0,0,0),u.clear(u.COLOR_BUFFER_BIT);let se=Math.max(0,Math.floor((t.x-S-j-1)*y)),_e=Math.min(h.width,Math.ceil((t.x-S+j+1)*y)),ie=Math.max(0,Math.floor((t.y-R-j-1)*y)),Ve=Math.min(h.height,Math.ceil((t.y-R+j+1)*y)),Ye=_e-se<h.width||Ve-ie<h.height;return Ye&&(u.enable(u.SCISSOR_TEST),u.scissor(se,h.height-Ve,Math.max(0,_e-se),Math.max(0,Ve-ie))),u.drawArrays(u.TRIANGLES,0,3),Ye&&u.disable(u.SCISSOR_TEST),!0};return addEventListener("scroll",ze,{capture:!0,passive:!0}),addEventListener("resize",me),u.clearColor(0,0,0,0),u.clear(u.COLOR_BUFFER_BIT),document.body.appendChild(h),re=a.drive(pe),{end:me,canvas:h}}function Kr(){return typeof window>"u"||document.hidden||matchMedia("(prefers-reduced-motion: reduce)").matches?!1:!!Wt()&&!!qa()}function jr(t,e={}){let n=1,o=ua(t,e,(a,s,h)=>{if(a<Ae.in){let M=a/Ae.in;return n=s+(1-s)*la(M)*M,{gather:n,haze:n,front:0,ring:0}}let u=a-Ae.in,l=D(u/Ae.run);if(l>=1)return null;let c=n*Math.max(0,1-u/Ae.release)**2,p=(Ae.peek+(1-Ae.peek)*(1-(1-l)**2.4))*h,f=(1-l)**1.2*la(D(u/Ae.ramp))*la(D(u/Ae.ringIn));return{gather:c,haze:c,front:p,ring:f}});return o&&o.end}function $a(t,e={}){en||ua(t,e,()=>null)?.end()}function Va(t,e={}){let n=0,o=0,a=0,s=0,h=!1,u=ua(t,e,(l,c,p)=>({gather:n,haze:o,front:a*p,ring:s}),()=>h);return u&&{lean:(l,c=l)=>{n=D(l,0,Xa),o=D(c)},ripple:(l,c)=>{a=D(l),s=D(c,0,Xa)},still:()=>{h=!0},end:u.end,canvas:u.canvas}}var Ae,qr,$r,Vr,Wn,pn,en,la,Xa,ca=cn(()=>{Un();Nn();Ae={span:420,reach:1.15,in:360,release:220,run:1100,ramp:140,ringIn:120,peek:.08,tight:28,pull:.16,falloff:.45,haze:16,crest:22,trough:8,wake:14,split:2},qr=120,$r=`#version 300 es
in vec2 aPos;
out vec2 vUV;
void main() {
  vUV = aPos * 0.5 + 0.5;
  vUV.y = 1.0 - vUV.y;
  gl_Position = vec4(aPos, 0.0, 1.0);
}`,Vr=`#version 300 es
precision highp float;
in vec2 vUV;
out vec4 outColor;
uniform sampler2D uPage;
uniform vec2  uRes;     // the field, CSS px
uniform float uDpr;
uniform vec2  uO;       // the point, CSS px from the field's top left
uniform float uSpan;    // the length the lean is measured by, CSS px
uniform float uReach;   // where the field ends, CSS px from the point
uniform float uScale;   // 0..1, how hard the page moves, by the span
uniform float uGather;  // 0..1, pull towards the point (a lean its caller drives: up to 2)
uniform float uHaze;    // 0..1, how much the gather softens
uniform float uFront;   // the crest, CSS px from the point
uniform float uWidth;   // crest half-width, CSS px
uniform float uRing;    // 0..1, ripple strength (fades as it travels)
uniform vec2  uLean;    // the pull at the point, and the share of the span it fades over
uniform vec4  uWave;    // the haze, the crest, the trough and the wake, CSS px
uniform float uSplit;   // how far apart the colours are read at the crest, CSS px
uniform vec4  uKeep;    // what is left as it is: its centre and its half size, CSS px (no size: nothing is)
uniform float uKeepR;   // its corner radius, CSS px

vec4 page(vec2 p, float lod) {
  return textureLod(uPage, clamp(p / uRes, vec2(0.0), vec2(1.0)), lod);
}

vec4 soft(vec2 p, float r) {
  if (r < 0.4) return page(p, 0.0);
  float lod = max(0.0, log2(r * uDpr / 5.0));
  vec4 acc = page(p, lod);
  for (int i = 1; i < 16; i++) {
    float fi = float(i);
    float a = fi * 2.39996;
    acc += page(p + vec2(cos(a), sin(a)) * sqrt(fi / 16.0) * r, lod);
  }
  return acc / 16.0;
}

void main() {
  vec2 px = vUV * uRes;
  vec2 d = px - uO;
  float dist = length(d);
  vec2 dir = dist > 0.001 ? d / dist : vec2(0.0);
  // The field ends where nothing is moved any more: past it the page itself shows.
  float within = 1.0 - smoothstep(0.6 * uReach, uReach, dist);

  // Gather: read further out near the point, so the page there is drawn in towards it. The
  // softening rings it: the point is where something is about to stand, and the blur comes in around it.
  float near = exp(-dist / (uLean.y * uSpan));
  vec2 move = d * uGather * uLean.x * near;
  float blur = uHaze * uWave.x * uScale * near * near * smoothstep(48.0, 48.0 + 0.22 * uSpan, dist);

  // The crest pushes the page on as it passes and a weaker trough behind it pulls back, so the
  // surface ripples and springs flat. It runs out of the point, every way alike.
  float u = (dist - uFront) / uWidth;
  float crest = exp(-u * u);
  float trough = exp(-pow(abs((u + 2.6) / 1.4), 2.0));
  move -= dir * (crest * uWave.y - trough * uWave.z) * uRing * uScale;
  // Heaviest just behind the crest, easing out ahead of it and over a longer run behind.
  blur += uWave.w * uScale * uRing * exp(-pow(abs((u * 0.5 + 0.2) / 0.9), 2.0));

  move *= within;
  blur *= within;

  // The picture shows only where it differs from the page under it.
  float shown = smoothstep(0.2, 1.2, length(move) + blur);
  // What was pressed is left as it is, live: the page leans in around it.
  if (uKeep.z > 0.0) {
    vec2 q = abs(px - uKeep.xy) - uKeep.zw + uKeepR;
    shown *= smoothstep(-0.5, 0.5, length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uKeepR);
  }
  // Where it does not show, the picture is not read at all. (Only this: the lines above stay as
  // they are written. Keeping the ripple's own lines for when a ripple runs would spare three
  // exponentials a pixel, and the compiler then rounds one value in two million another way.)
  if (shown <= 0.0) {
    outColor = vec4(0.0);
    return;
  }

  vec2 sp = px + move;
  vec4 col = soft(sp, blur);

  // A hairline of colour either side of the crest, as soft as the page around it.
  float split = crest * uRing * uSplit * uScale * within;
  if (split > 0.3) {
    float lod = max(0.0, log2(blur * uDpr / 5.0));
    col.r = page(sp + dir * split, lod).r;
    col.b = page(sp - dir * split, lod).b;
  }

  outColor = vec4(col.rgb * shown, shown);
}`,Wn=.19;en=null,la=t=>t*t*(3-2*t);Xa=2});function Za(t){let e={type:t,anticipation:.5,travel:2.28,launchGap:0,linger:-.35,rimFade:3.03,returnSpeed:1.45,pull:24,inhale:56,gatherGlow:.33,gatherDots:1,amplitude:34,lensWidth:150,aberration:.78,swell:22,blur:18,blurAhead:90,blurBehind:240,lead:130,tail:300,strength:.92,rimWidth:14,rimUnevenness:1,rimStrength:.82,rimSoftness:343,cornerRadius:62,rimPulse:.6,hairlineWidth:1.5,hairlineOpacity:.9,hairlineWhite:.95,hairlineLinger:.47,hairlineFade:3,orientation:.5,particleCount:64,particleSize:1.8,particleReach:150,particleFlight:30,particleGap:24,particleLife:2.19,particleSpread:1,palette:Ya.colorful};return t!=="center"?e:{...e,anticipation:.25,travel:3.43,rimFade:2.51,hairlineLinger:.96,strength:.6,rimStrength:.6,aberration:0,gatherGlow:0,gatherDots:0,particleCount:89,particleLife:3.93,particleSpread:.64,palette:Ya.green,cornerRadius:48,pull:14.4,inhale:33.6,amplitude:20.4,lensWidth:90,swell:13.2,blur:10.8,blurAhead:54,blurBehind:144,lead:78,tail:180,rimSoftness:205.8,particleReach:90,particleFlight:18,particleGap:11}}function ha(t){return t.anticipation+Math.max(t.travel*.6,t.linger+t.rimFade,t.linger+t.hairlineLinger+t.hairlineFade,t.particleLife)}function fa(t,e,n,o){let a=(s,h,u)=>{let l=1-s;return 3*l*l*s*h+3*l*s*s*u+s*s*s};return s=>{if(s<=0)return 0;if(s>=1)return 1;let h=0,u=1;for(let l=0;l<24;l++){let c=(h+u)/2;a(c,t,n)<s?h=c:u=c}return a((h+u)/2,e,o)}}function Zr(t){let e=t.easeX1??.22,n=t.easeY1??1,o=t.easeX2??.36,a=t.easeY2??1;return e===.22&&n===1&&o===.36&&a===1?Ja:((e!==Ln[0]||n!==Ln[1]||o!==Ln[2]||a!==Ln[3])&&(Ln=[e,n,o,a],Ka=fa(Math.min(Math.max(e,0),1),n,Math.min(Math.max(o,0),1),a)),Ka)}function ma(){return{ox:0,oy:0,tilt:0,spine:0,radius:0,moved:0,squash:1,time:0,energy:0,swell:0,width:0,height:0,gravity:0,glow:0,clearRadius:0,hairClearRadius:0,rim:0,sparkle:0,flying:0,launched:!1,hasCleared:!1,ring:!1,sideways:!1,hold:0}}function Qa(t,e,n,o,a,s,h){let u=ha(a),l=Math.min(Math.max(t,0),1)*u,c=l-a.anticipation,p=ut(0,Math.max(a.anticipation,.001),l),f=Math.min(Math.max(c/a.travel,0),1),M=Zr(a)(f),S=a.type==="center",R=a.type==="horizontal",L=S?1:Jr,G=e.x+e.w/2,B=e.y+e.h/2,E=Math.min(e.w,e.h)/2,y=R?e.h:e.w,T=S?0:Math.max(0,y/2-E),m=R?Math.PI/2:0,F=Math.cos(m),U=Math.sin(m),O=0;if(!S&&s){let pe=R?s.y-B:s.x-G;O=Math.min(Math.max(pe/Math.max(y/2,1),-1),1)}let q=O*y/2*a.orientation,ee=O*a.orientation*no,ue=m+ee,_=ut(0,.45,M),K=Math.cos(ue),he=Math.sin(ue),Z=0;for(let pe=0;pe<4;pe++){let w=(pe&1?n:0)-G-q*F,le=(pe&2?o:0)-B-q*U;Z=Math.max(Z,Math.hypot((K*w+he*le)*L,-he*w+K*le))}let H=Z+(a.swell+gn)*L,ce=1-ut(ao,ro,f),be=E+Math.max(a.launchGap,0),X=c<0?be+a.inhale*(1-p):be+(H+to-be)*M,re=Math.min(eo*Math.max(a.gatherGlow,0),1),me=E-a.rimSoftness,ze=Z+(a.rimSoftness+a.swell)*L,I=h??ma(),oe=ut(0,.1,M);return I.ox=G+q*oe*F,I.oy=B+q*oe*U,I.tilt=m+ee*oe,I.spine=T*(1-_),I.radius=X,I.moved=M,I.squash=1+(L-1)*ut(0,.5,M),I.time=l,I.energy=ut(0,.05,f)*ce,I.swell=a.swell*ut(0,.3,M),I.width=n,I.height=o,I.gravity=a.pull*p*(1-ut(0,Qr,c)),I.glow=c<0?re*p:(re+(1-re)*ut(0,.07,f))*ce,I.clearRadius=me+(ze-me)*ja((c-a.linger)/Math.max(a.rimFade,.01)),I.hairClearRadius=me+(ze-me)*ja((c-a.linger-a.hairlineLinger)/Math.max(a.hairlineFade,.01)),I.rim=a.rimStrength*ut(0,.1,f)*(1-ut(.9,1,l/u)),I.sparkle=ut(0,Math.max(a.anticipation,.001)*.35,l),I.flying=Math.max(c,0),I.launched=c>0,I.hasCleared=X>H,I.ring=S,I.sideways=R,I.hold=S?E:0,I}function er(t,e,n,o,a){let s=Math.max(e/2-o,0),h=Math.max(n/2-o,0),u=4*(s+h+.5*Math.PI*o),l=oo;for(let c=0;c<tn;c++){let p=da(c,12.9898,1.3),f=da(c,78.233,4.1),M=da(c,39.425,2.7),S=u*(c+.35*p)/tn+t*(-22+44*f)*(1+2*a),R=u/tn*(.2+.25*M),L=(.25+.3*a)*Math.sin(t*(1.1+1.2*p)*(1+a)+c*2.4);l[c*3]=S,l[c*3+1]=R,l[c*3+2]=(.2+2.6*f)*(1+L)}return l}function tr(t){let e=[];for(let n=0;n<Math.round(t.particleCount);n++){let o=n+1,a=h=>o*h%1,s=a(.5497004779);e.push({index:o,column:(a(.7548776662)*2-1)*.92,heading:a(.7548776662)*2*Math.PI,pace:.35+.72*Math.sqrt(a(.8191725134)),drift:15+50*a(.6710436067),sway:3+11*a(.4142135624),swayRate:2.5+3.5*a(.7320508076),twinkleRate:8+12*a(.2360679775),phase:a(.6180339887)*2*Math.PI,life:t.particleLife*(.4+.6*a(.6457513111)),size:t.particleSize*(.55+.45*s*s),brightness:.3+.7*a(.6055512755),hop:.16+.14*a(.1231056256),hopOffset:a(.472135955)})}return e}function nr(t,e,n,o,a={x:0,y:0,a:0}){let s=.5+.5*Math.sin(e.time*t.twinkleRate+t.phase),h=t.brightness*(.7+.3*s),u=Math.min(Math.max(o.particleSpread,0),1),l=n.x+n.w/2,c=n.y+n.h/2;if(!e.launched){let y=e.time/t.hop+t.hopOffset,T=Math.floor(y),m=y-T,F=ut(0,.25,m)*(1-ut(.55,1,m)),U=1-ut(o.anticipation*.75,o.anticipation,e.time),O=e.sparkle*F*U*h*o.gatherDots;if(e.ring){let I=Hn(t.index,T,1)*2*Math.PI,oe=Math.min(n.w,n.h)/2+o.particleGap+o.particleFlight,w=oe+Math.max(o.particleReach-oe,0)*Hn(t.index,T,2)-o.particleFlight*m*m;return a.x=l+Math.cos(I)*w,a.y=c+Math.sin(I)*w,a.a=O,a}let q=(e.sideways?n.h:n.w)/2,ee=(e.sideways?n.w:n.h)/2,ue=(Hn(t.index,T,1)*2-1)*(q+24),_=o.particleGap+o.particleFlight,K=_+Math.max(o.particleReach-_,0)*Hn(t.index,T,2),he=Math.min(n.w,n.h)/2,Z=ee+K,H=Math.min(Math.max(ue,-q+he),q-he),ce=e.sideways?l+Z:l+ue,be=e.sideways?c+ue:c-Z,X=(e.sideways?l+ee:l+H)-ce,re=(e.sideways?c+H:c-ee)-be,me=Math.max(Math.hypot(X,re),1),ze=o.particleFlight*m*m;return a.x=ce+X/me*ze,a.y=be+re/me*ze,a.a=O,a}let f=(1-ut(t.life*.55,t.life,e.flying))*h,M=t.sway*Math.sin(t.swayRate*e.flying+t.phase)*Math.min(e.flying/.25,1);if(e.ring){let y=Math.min(n.w,n.h)/2,T=y+((e.radius-y)*t.pace+t.drift*e.flying)*u,m=Math.cos(t.heading),F=Math.sin(t.heading);return a.x=e.ox+m*T-F*M,a.y=e.oy+F*T+m*M,a.a=f,a}let S=Math.min(n.w,n.h)/2,R=1+so*e.moved*t.pace*u,L=t.column*(e.sideways?n.h:n.w)/2*R+M,G=(S+(e.radius-S)*t.pace*u)*(1-io*t.column*t.column)+t.drift*e.flying*u,B=Math.cos(e.tilt),E=Math.sin(e.tilt);return a.x=e.ox+B*L+E*G,a.y=e.oy+E*L-B*G,a.a=f,a}function Xn(t){let e=l=>{let c=l/255;return c<=.04045?c/12.92:Math.pow((c+.055)/1.055,2.4)},[n,o,a]=[e(t[0]),e(t[1]),e(t[2])],s=Math.cbrt(.4122214708*n+.5363325363*o+.0514459929*a),h=Math.cbrt(.2119034982*n+.6806995451*o+.1073969566*a),u=Math.cbrt(.0883024619*n+.2817188376*o+.6299787005*a);return[.2104542553*s+.793617785*h-.0040720468*u,1.9779984951*s-2.428592205*h+.4505937099*u,.0259040371*s+.7827717662*h-.808675766*u]}var Ya,Ja,Ln,Ka,ja,ut,gn,Jr,Qr,eo,to,no,ao,ro,tn,oo,da,so,io,Hn,pa=cn(()=>{Ya={colorful:{colors:[[255,201,21],[126,196,255],[180,40,230],[235,100,160],[255,176,122],[154,160,255],[127,217,238]],ahead:[255,122,182],behind:[90,190,255]},green:{colors:[[53,186,0],[140,235,90],[0,196,110],[190,250,130],[40,160,60],[110,225,160],[90,210,40]],ahead:[196,255,120],behind:[0,150,70]},ocean:{colors:[[40,120,255],[90,200,255],[20,80,200],[120,230,240],[60,150,255],[150,180,255],[0,180,220]],ahead:[150,230,255],behind:[30,70,220]},sunset:{colors:[[255,140,60],[255,90,120],[255,200,80],[240,70,90],[255,170,120],[220,90,200],[255,120,80]],ahead:[255,220,120],behind:[200,60,160]},mono:{colors:[[240,240,245],[200,205,215],[255,255,255],[170,175,190],[225,228,235],[190,195,205],[245,245,250]],ahead:[255,255,255],behind:[160,165,180]}};Ja=fa(.22,1,.36,1),Ln=[.22,1,.36,1],Ka=Ja;ja=fa(.42,0,.58,1),ut=(t,e,n)=>{let o=Math.min(Math.max((n-t)/(e-t),0),1);return o*o*(3-2*o)};gn=60,Jr=1.4,Qr=.22,eo=.5,to=100,no=.45,ao=.2,ro=.55;tn=7,oo=new Float32Array(tn*3),da=(t,e,n)=>{let o=Math.sin(t*e+n)*43758.5453;return o-Math.floor(o)};so=.22,io=.3,Hn=(t,e,n)=>{let o=Math.sin(t*12.9898+e*78.233+n*37.719)*43758.5453;return o-Math.floor(o)}});function ar(t,e,n){let o=t.createShader(e);if(t.shaderSource(o,n),t.compileShader(o),!t.getShaderParameter(o,t.COMPILE_STATUS))throw new Error(`${e===t.VERTEX_SHADER?"vertex":"fragment"} shader: ${t.isContextLost()?"context lost":t.getShaderInfoLog(o)}`);return o}function qn(t,e,n){let o=t.createProgram();if(t.attachShader(o,ar(t,t.VERTEX_SHADER,e)),t.attachShader(o,ar(t,t.FRAGMENT_SHADER,n)),t.bindAttribLocation(o,0,"aPos"),t.bindAttribLocation(o,0,"aDot"),t.linkProgram(o),!t.getProgramParameter(o,t.LINK_STATUS))throw new Error(t.getProgramInfoLog(o)||"link");let a=new Map;return{p:o,loc:h=>(a.has(h)||a.set(h,t.getUniformLocation(o,h)),a.get(h))}}function rr(t){let e=t;return{w:e.naturalWidth||e.videoWidth||e.displayWidth||e.width||1,h:e.naturalHeight||e.videoHeight||e.displayHeight||e.height||1}}var ga,lo,uo,co,ho,fo,mo,nn,$n,or=cn(()=>{pa();ga=`#version 300 es
in vec2 aPos;
out vec2 vUv;
void main() {
  vUv = aPos * 0.5 + 0.5;
  gl_Position = vec4(aPos, 0.0, 1.0);
}`,lo=`#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
uniform vec2 uStep;
uniform float uSigma;
out vec4 outColor;
void main() {
  float r = ceil(uSigma * 3.0);
  vec4 acc = vec4(0.0);
  float wsum = 0.0;
  for (float i = -48.0; i <= 48.0; i += 1.0) {
    if (abs(i) > r) continue;
    float w = exp(-0.5 * i * i / (uSigma * uSigma));
    acc += texture(uTex, vUv + uStep * i) * w;
    wsum += w;
  }
  outColor = acc / wsum;
}`,uo=`#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
uniform float uLod;
out vec4 outColor;
void main() { outColor = textureLod(uTex, vUv, uLod); }`,co=`#version 300 es
precision highp float;
uniform vec2 uSize;
uniform vec2 uPx;
uniform float uF[19];
uniform sampler2D uC0;
uniform sampler2D uC1;
uniform sampler2D uC2;
uniform sampler2D uR0;
uniform sampler2D uR1;
uniform sampler2D uR2;
uniform int uContent;
uniform int uRevealed;
uniform int uLens;
uniform int uLive;
uniform int uSame;
uniform int uRound;
uniform float uFloor;
uniform float uRelease;
uniform float uAmplitude;
uniform float uLensWidth;
uniform float uAberration;
uniform float uBlur;
uniform float uBlurAhead;
uniform float uBlurBehind;
uniform float uNear;
uniform vec3 uPal[9];
uniform int uPalCount;
uniform vec3 uAhead;
uniform vec3 uBehind;
uniform float uLead;
uniform float uTail;
uniform float uStrength;
uniform float uRimWidth;
uniform float uRimSoftness;
uniform float uCorner;
uniform float uUneven;
uniform float uPulse;
uniform float uHairW;
uniform float uHairO;
uniform float uHairWhite;
uniform vec3 uLumps[${tn}];
out vec4 outColor;

const float coverZone = ${gn.toFixed(1)};
const float PI = 3.14159265;

struct Field { float d; vec2 n; vec2 q; vec2 raw; float g; };

float heldAt(vec2 p) {
  if (uF[16] <= 0.0) return 1.0;
  return smoothstep(uF[16] * 0.9, uF[16] * 1.8, length(p - vec2(uF[0], uF[1])));
}

Field fieldAt(vec2 p) {
  vec2 raw = p - vec2(uF[0], uF[1]);
  float cs = cos(uF[14]), sn = sin(uF[14]);
  vec2 q = vec2(cs * raw.x + sn * raw.y, -sn * raw.x + cs * raw.y);
  float spine = uF[2], radius = uF[3], squash = uF[4], time = uF[5], swell = uF[7];
  float mx = q.x * squash;
  vec2 v = vec2(max(abs(mx) - spine, 0.0), q.y);
  float l = max(length(v), 1e-3);
  vec2 grad = vec2(v.x * sign(q.x) * squash, v.y) / l;
  float g = max(length(grad), 1e-3);
  float bend;
  if (uF[15] > 0.5) {
    float a = atan(q.y, q.x);
    bend = 0.62 * sin(2.0 * a + time * 1.1) + 0.38 * sin(3.0 * a - time * 1.5 + 1.7);
  } else {
    float s = mx * 0.0058;
    bend = 0.62 * sin(s + time * 1.1) + 0.38 * sin(s * 2.1 - time * 1.5 + 1.7);
  }
  vec2 n = grad / g;
  Field o;
  o.d = (l - radius) / g + swell * bend;
  o.n = vec2(cs * n.x - sn * n.y, sn * n.x + cs * n.y);
  o.q = q;
  o.raw = raw;
  o.g = g;
  return o;
}

/* The progressive blur, as the stacked blurred copies: near over sharp, far
   over that, each taking over where the last ends.

   Every read names its level. These calls sit inside branches that differ
   from one pixel to the next, where the derivatives a plain texture() picks
   its mip level from are undefined: along each branch's boundary it would
   read a far smaller level, and draw the boundary as a thin dotted line. */
vec3 side(sampler2D a, sampler2D b, sampler2D c, vec2 s, float tn, float tf) {
  vec2 uv = clamp(s, vec2(0.5), uSize - 0.5) / uSize;
  vec3 col = textureLod(a, uv, 0.0).rgb;
  if (tn > 0.0) col = mix(col, textureLod(b, uv, 0.0).rgb, tn);
  if (tf > 0.0) col = mix(col, textureLod(c, uv, 0.0).rgb, tf);
  return col;
}

const vec3 spectrum[5] = vec3[5](
  vec3(0.571, 0.0, 0.0), vec3(0.343, 0.206, 0.0), vec3(0.086, 0.588, 0.086), vec3(0.0, 0.206, 0.343), vec3(0.0, 0.0, 0.571)
);

vec3 lensed(int which, vec2 s, vec2 split, float tn, float tf) {
  if (dot(split, split) < 0.0625) {
    return which == 0 ? side(uC0, uC1, uC2, s, tn, tf) : side(uR0, uR1, uR2, s, tn, tf);
  }
  vec3 o = vec3(0.0);
  for (int i = 0; i < 5; i++) {
    float along = float(i) / 4.0 * 2.0 - 1.0;
    vec3 c = which == 0 ? side(uC0, uC1, uC2, s + split * along, tn, tf) : side(uR0, uR1, uR2, s + split * along, tn, tf);
    o += c * spectrum[i];
  }
  return o;
}

float continuousRectSDF(vec2 p, vec2 halfSize, float radius) {
  float a = min(radius * 1.528665, min(halfSize.x, halfSize.y));
  vec2 q = abs(p) - (halfSize - a);
  if (q.x <= 0.0 || q.y <= 0.0) return max(abs(p.x) - halfSize.x, abs(p.y) - halfSize.y);
  const float n = 3.26;
  vec2 u = q / a;
  float norm = pow(pow(u.x, n) + pow(u.y, n), 1.0 / n);
  vec2 gg = pow(u / max(norm, 1e-4), vec2(n - 1.0));
  return (norm - 1.0) * a / max(length(gg), 1e-3);
}

/* The area's edge: the continuous corners of an iOS screen, or the circular
   ones CSS draws. */
float edgeSDF(vec2 p, vec2 halfSize, float radius) {
  if (uRound == 0) return continuousRectSDF(p, halfSize, radius);
  float r = min(radius, min(halfSize.x, halfSize.y));
  vec2 q = abs(p) - (halfSize - r);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec2 perimeterAt(vec2 p, vec2 halfSize, float r) {
  float ex = max(halfSize.x - r, 0.0);
  float ey = max(halfSize.y - r, 0.0);
  float arc = 0.5 * PI * r;
  float P = 4.0 * (ex + ey + arc);
  float ax = abs(p.x), ay = abs(p.y);
  if (ax > ex && ay > ey) {
    vec2 v = p - vec2(sign(p.x) * ex, sign(p.y) * ey);
    float a, base;
    if (p.x >= 0.0 && p.y < 0.0) { a = atan(v.x, -v.y); base = ex; }
    else if (p.x >= 0.0) { a = atan(v.y, v.x); base = ex + arc + 2.0 * ey; }
    else if (p.y >= 0.0) { a = atan(-v.x, v.y); base = 3.0 * ex + 2.0 * arc + 2.0 * ey; }
    else { a = atan(-v.y, -v.x); base = 3.0 * ex + 3.0 * arc + 4.0 * ey; }
    return vec2(base + r * clamp(a, 0.0, 0.5 * PI), P);
  }
  bool sideHit = ax > ex ? true : (ay > ey ? false : (halfSize.x - ax) < (halfSize.y - ay));
  if (sideHit) return vec2(p.x >= 0.0 ? ex + arc + (p.y + ey) : 3.0 * ex + 3.0 * arc + 2.0 * ey + (ey - p.y), P);
  return vec2(p.y < 0.0 ? (p.x >= 0.0 ? p.x : P + p.x) : ex + 2.0 * arc + 2.0 * ey + (ex - p.x), P);
}

float rimThickness(float s, float P) {
  float t = 0.08;
  for (int i = 0; i < ${tn}; i++) {
    float ds = s - uLumps[i].x;
    ds -= P * floor(ds / P + 0.5);
    float k = ds / uLumps[i].y;
    t += uLumps[i].z * exp(-k * k);
  }
  return t / 1.0498;
}

float dither(vec2 p) { return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715)))) - 0.5; }

vec3 paletteAt(float u) {
  float x = fract(u) * float(uPalCount);
  int i = min(int(x), uPalCount - 1);
  int j = i + 1 == uPalCount ? 0 : i + 1;
  float m = fract(x);
  m = m * m * (3.0 - 2.0 * m);
  return mix(uPal[i], uPal[j], m);
}

vec3 oklabToSRGB(vec3 c) {
  float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
  float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
  float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
  l = l * l * l; m = m * m * m; s = s * s * s;
  vec3 lin = clamp(vec3(
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
  ), 0.0, 1.0);
  return mix(12.92 * lin, 1.055 * pow(lin, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), lin));
}

void main() {
  vec2 p = vec2(gl_FragCoord.x, uPx.y - gl_FragCoord.y) * (uSize.x / uPx.x);

  if (uLive == 0) {
    outColor = vec4(uRevealed == 1 ? textureLod(uR0, p / uSize, 0.0).rgb : textureLod(uC0, p / uSize, 0.0).rgb, 1.0);
    return;
  }

  Field w = fieldAt(p);
  float energy = uF[6], gravity = uF[10];
  float held = heldAt(p);

  // \u2500\u2500\u2500 The two screens, through the swell (waveLens) \u2500\u2500\u2500
  vec2 s = p;
  vec2 split = vec2(0.0);
  if (uLens == 1) {
    float u = w.d / (uLensWidth * (w.d > 0.0 ? 0.85 : 1.5));
    float lift = exp(-u * u);
    float r = max(length(w.raw), 1.0);
    vec2 swollen = w.n * energy * uAmplitude * lift * held;
    vec2 inward = w.raw / r;
    s = p - swollen + inward * gravity * exp(-r / 900.0) * held;
    split = (swollen - inward * gravity * exp(-r / 240.0) * held) * uAberration;
  }
  // The progressive blur, read where the pixel is (waveBlurMask).
  float bu = w.d / (w.d > 0.0 ? uBlurAhead : uBlurBehind);
  float radius = energy * uBlur * exp(-bu * bu) * held;
  float tn = clamp(radius / max(uNear, 1e-3), 0.0, 1.0);
  tn = tn * tn * (3.0 - 2.0 * tn);
  float tf = clamp((radius - uNear) / max(uBlur - uNear, 1e-3), 0.0, 1.0);
  tf = tf * tf * (3.0 - 2.0 * tf);

  float cover = 1.0;
  if (uContent == 1 && uF[17] > 0.5) cover = smoothstep(-coverZone, coverZone, w.d);
  if (uContent == 0) cover = 0.0;

  // How much of this pixel the canvas owns. All of it when opaque; over a
  // page, only what the wave changes: where the lens moves, splits or blurs
  // the screen, and where the revealed screen has taken over from the
  // content the page is still showing. Each reaches 1 well before its
  // effect can be seen, so the hand-over to the page has no seam.
  float own = uFloor;
  if (own < 1.0) {
    float moved = max(smoothstep(0.03, 0.4, length(s - p)), smoothstep(0.03, 0.4, length(split)));
    own = max(own, max(moved, smoothstep(0.0, 0.6, radius)));
    // (Ours, for a whole page: behind the front the page itself is the revealed screen already, so
    // the canvas lets go of it uRelease points behind the front. 0: it keeps all of it, as the package does.)
    float kept = uRelease > 0.0 ? smoothstep(-uRelease - 40.0, -uRelease, w.d) : 1.0;
    if (uSame == 0 && uContent == 1) own = max(own, (1.0 - smoothstep(0.9, 1.0, cover)) * kept);
  }

  vec3 col = vec3(0.0);
  if (own > 0.0) {
    if (uSame == 1) {
      col = lensed(0, s, split, tn, tf);
    } else {
      bool showRevealed = uRevealed == 1 && w.d <= coverZone + 6.0 && cover < 1.0;
      if (showRevealed) col = lensed(1, s, split, tn, tf);
      if (cover > 0.0) col = mix(col, lensed(0, s, split, tn, tf), cover);
    }
  }

  // \u2500\u2500\u2500 The colour (waveBand) \u2500\u2500\u2500
  float d = w.d, time = uF[5], glow = uF[11], rim = uF[13];
  vec2 c = p - uSize * 0.5;
  float inset = max(-edgeSDF(c, uSize * 0.5, uCorner), 0.0);
  bool nearEdge = rim > 0.0 && inset < max(uRimWidth * 2.2 * (1.0 + 1.9 * uUneven), uHairW * 0.5 + 0.75);
  if (glow <= 0.0 && !nearEdge) {
    outColor = vec4((col + dither(gl_FragCoord.xy) / 255.0) * own, own);
    return;
  }
  bool ring = uF[15] > 0.5;
  float turn = atan(w.q.y, w.q.x);
  float along = w.q.x * 0.0068;
  float lobes = ring
    ? 0.5 + 0.5 * sin(2.0 * turn + time * 1.4) * cos(turn - time * 0.7 + 1.2)
    : 0.5 + 0.5 * sin(along * 1.3 + time * 1.4) * cos(along * 0.6 - time * 0.7 + 1.2);
  float bandA = 0.0;
  if (glow > 0.0 && d < uLead) {
    if (d >= 0.0) {
      float k = 1.0 - d / uLead;
      bandA = k * k * k * (k * (k * 6.0 - 15.0) + 10.0);
    } else {
      bandA = pow(1.0 - clamp(-d / (uTail * mix(0.6, 1.3, lobes)), 0.0, 1.0), 2.3);
    }
    bandA *= glow * uStrength * mix(0.6, 1.0, exp(-inset / 140.0)) * held;
  }
  float aroundA = atan(c.y / uSize.y, c.x / uSize.x);
  float rimA = 0.0;
  float hairA = 0.0;
  float shimmer = 0.5;
  if (nearEdge) {
    vec2 edge = perimeterAt(c, uSize * 0.5, uCorner);
    float thickness = 1.0;
    if (uUneven > 0.0) thickness = max(1.0 + (rimThickness(edge.x, edge.y) - 1.0) * uUneven, 0.04);
    float hk = inset / (uRimWidth * thickness);
    float hug = exp(-hk * hk);
    float reached = 1.0 - smoothstep(-uLead * 0.7, uLead * 0.5, d);
    float kept = smoothstep(-uRimSoftness, uRimSoftness, d + (uF[3] - uF[12]) / w.g);
    shimmer = 0.5 + 0.5 * sin(time * 3.4 - edge.x / edge.y * 4.0 * PI);
    rimA = hug * reached * kept * rim * mix(1.0, 0.7 + 0.3 * shimmer, uPulse);
    if (uHairW > 0.0) {
      float line = 1.0 - smoothstep(uHairW * 0.5, uHairW * 0.5 + 0.75, inset);
      float hairKept = smoothstep(-uRimSoftness, uRimSoftness, d + (uF[3] - uF[18]) / w.g);
      hairA = line * reached * hairKept * rim * uHairO
        * mix(0.5, 1.0, smoothstep(0.1, 1.5, thickness))
        * mix(1.0, 0.55 + 0.45 * shimmer, uPulse);
    }
  }
  float a = 1.0 - (1.0 - bandA) * (1.0 - rimA);
  float total = 1.0 - (1.0 - a) * (1.0 - hairA);
  if (total <= 0.0005) {
    outColor = vec4((col + dither(gl_FragCoord.xy) / 255.0) * own, own);
    return;
  }
  float flow = 0.62 + (ring ? turn / (2.0 * PI) : along * 0.2) + time * 0.13 + d * 0.0015 + (ring ? 0.0 : 0.05 * sin(w.q.y * 0.009 + time));
  vec3 lab = paletteAt(flow);
  lab = mix(lab, uAhead, 0.5 * exp(-pow((d - 30.0) / 50.0, 2.0)));
  lab = mix(lab, uBehind, 0.5 * exp(-pow((d + 84.0) / 72.0, 2.0)));
  lab.yz *= 1.22;
  lab = mix(lab, vec3(0.99, 0.0, 0.0), 0.7 * exp(-pow((d + 8.0) / 26.0, 2.0)));
  vec3 rimLab = paletteAt(aroundA / (2.0 * PI) + time * (0.12 + 0.25 * uPulse) + inset * 0.0012);
  rimLab.yz *= 1.1;
  lab = mix(lab, rimLab, rimA / (rimA + bandA + 1e-4));
  vec3 rgb = oklabToSRGB(lab);
  if (hairA > 0.0) {
    vec3 hair = mix(oklabToSRGB(rimLab), vec3(1.0), uHairWhite * (0.5 + 0.5 * shimmer));
    rgb = (rgb * a * (1.0 - hairA) + hair * hairA) / total;
  }
  float noise = dither(gl_FragCoord.xy) * 2.0 / 255.0;
  // The colour over the screens, as the band view over the transition \u2014
  // premultiplied, so it lies as well over the page where the canvas is clear.
  float over = clamp(total + noise, 0.0, 1.0);
  outColor = vec4(col * own * (1.0 - over) + clamp(rgb + noise, 0.0, 1.0) * over, 1.0 - (1.0 - own) * (1.0 - over));
}`,ho=`#version 300 es
in vec3 aDot;
uniform vec2 uSize;
uniform float uPoint;
out float vA;
void main() {
  vec2 clip = vec2(aDot.x / uSize.x * 2.0 - 1.0, 1.0 - aDot.y / uSize.y * 2.0);
  gl_Position = vec4(clip, 0.0, 1.0);
  gl_PointSize = uPoint;
  vA = aDot.z;
}`,fo=`#version 300 es
precision highp float;
in float vA;
uniform float uScale;
uniform float uPoint;
out vec4 outColor;
void main() {
  float a = fract(vA);
  float size = floor(vA) / 10.0;
  float r = length(gl_PointCoord - 0.5) * uPoint;
  float edge = size * uScale * 0.5;
  float cov = clamp(edge - r + 0.5, 0.0, 1.0);
  outColor = vec4(vec3(1.0) * a * cov, a * cov);
}`;mo=["uC0","uC1","uC2","uR0","uR1","uR2"],nn=7;$n=class{constructor(e,n={}){this.canvas=e;this.alpha=!!n.alpha;let o=e.getContext("webgl2",{antialias:!1,premultipliedAlpha:!0,alpha:this.alpha,depth:!1,stencil:!1,preserveDrawingBuffer:!1});if(this.ok=!!o,this.gl=o,!o){this.quad=this.dots=null,this.main=this.blur=this.copy=this.dot=null;return}this.main=qn(o,ga,co),this.blur=qn(o,ga,lo),this.copy=qn(o,ga,uo),this.dot=qn(o,ho,fo),this.quad=o.createBuffer(),o.bindBuffer(o.ARRAY_BUFFER,this.quad),o.bufferData(o.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),o.STATIC_DRAW),this.dots=o.createBuffer()}canvas;gl;quad;dots;main;blur;copy;dot;screens={content:null,revealed:null};blank=null;sizePt={w:1,h:1};farBlur=-1;field=new Float32Array(19);dotsSize=0;pal=new Float32Array(27);palKey=null;ahead=new Float32Array(3);behind=new Float32Array(3);alpha;ok;get lost(){return!this.ok||this.gl.isContextLost()}get maxTextureSize(){return this.ok?this.gl.getParameter(this.gl.MAX_TEXTURE_SIZE):0}has(e){return!!this.screens[e]}texture(e,n,o,a=!1){let s=this.gl,h=s.createTexture();return s.bindTexture(s.TEXTURE_2D,h),s.pixelStorei(s.UNPACK_PREMULTIPLY_ALPHA_WEBGL,!1),o?s.texImage2D(s.TEXTURE_2D,0,s.RGBA,s.RGBA,s.UNSIGNED_BYTE,o):s.texImage2D(s.TEXTURE_2D,0,s.RGBA,e,n,0,s.RGBA,s.UNSIGNED_BYTE,null),s.texParameteri(s.TEXTURE_2D,s.TEXTURE_MIN_FILTER,a?s.LINEAR_MIPMAP_LINEAR:s.LINEAR),s.texParameteri(s.TEXTURE_2D,s.TEXTURE_MAG_FILTER,s.LINEAR),s.texParameteri(s.TEXTURE_2D,s.TEXTURE_WRAP_S,s.CLAMP_TO_EDGE),s.texParameteri(s.TEXTURE_2D,s.TEXTURE_WRAP_T,s.CLAMP_TO_EDGE),a&&s.generateMipmap(s.TEXTURE_2D),h}target(e,n){let o=this.gl,a=this.texture(e,n),s=o.createFramebuffer();return o.bindFramebuffer(o.FRAMEBUFFER,s),o.framebufferTexture2D(o.FRAMEBUFFER,o.COLOR_ATTACHMENT0,o.TEXTURE_2D,a,0),{tex:a,fb:s,w:e,h:n}}drop(e){e&&(this.gl.deleteTexture(e.tex),this.gl.deleteFramebuffer(e.fb))}quadDraw(e){let n=this.gl;n.useProgram(e.p),n.bindBuffer(n.ARRAY_BUFFER,this.quad),n.enableVertexAttribArray(0),n.vertexAttribPointer(0,2,n.FLOAT,!1,0,0),n.drawArrays(n.TRIANGLE_STRIP,0,4)}blurred(e,n,o,a,s){let h=this.gl,u=n/this.sizePt.w,l=a*u,c=Math.max(1,Math.round(l/5)),p=Math.max(1,Math.round(n/c)),f=Math.max(1,Math.round(o/c)),M=s;(!M||M.w!==p||M.h!==f)&&(this.drop(M),M=this.target(p,f));let S=this.scratch(p,f);h.viewport(0,0,p,f),h.bindFramebuffer(h.FRAMEBUFFER,M.fb),h.activeTexture(h.TEXTURE0),h.bindTexture(h.TEXTURE_2D,e),h.useProgram(this.copy.p),h.uniform1i(this.copy.loc("uTex"),0),h.uniform1f(this.copy.loc("uLod"),Math.log2(c)),this.quadDraw(this.copy);let R=l/c;return h.useProgram(this.blur.p),h.uniform1i(this.blur.loc("uTex"),0),h.uniform1f(this.blur.loc("uSigma"),Math.max(R,.01)),h.bindFramebuffer(h.FRAMEBUFFER,S.fb),h.bindTexture(h.TEXTURE_2D,M.tex),h.uniform2f(this.blur.loc("uStep"),1/p,0),this.quadDraw(this.blur),h.bindFramebuffer(h.FRAMEBUFFER,M.fb),h.bindTexture(h.TEXTURE_2D,S.tex),h.uniform2f(this.blur.loc("uStep"),0,1/f),this.quadDraw(this.blur),h.bindFramebuffer(h.FRAMEBUFFER,null),M}scratches=new Map;scratch(e,n){let o=`${e}x${n}`,a=this.scratches.get(o);return a||(a=this.target(e,n),this.scratches.set(o,a)),a}setScreen(e,n,o,a,s="content"){if(!this.ok)return;let h=this.gl,{w:u,h:l}=rr(e);this.sizePt.w=n,this.sizePt.h=o;let c=this.screens[s];c&&(c.w!==u||c.h!==l)&&(this.dropScreen(c),c=null),c?(h.bindTexture(h.TEXTURE_2D,c.sharp),h.pixelStorei(h.UNPACK_PREMULTIPLY_ALPHA_WEBGL,!1),h.texImage2D(h.TEXTURE_2D,0,h.RGBA,h.RGBA,h.UNSIGNED_BYTE,e),h.generateMipmap(h.TEXTURE_2D)):c={sharp:this.texture(u,l,e,!0),near:null,far:null,w:u,h:l},c.near=this.blurred(c.sharp,c.w,c.h,nn,c.near),c.far=this.blurred(c.sharp,c.w,c.h,Math.max(a,nn),c.far),this.screens[s]=c,this.farBlur=a}setSize(e,n){this.sizePt.w=Math.max(e,1),this.sizePt.h=Math.max(n,1)}clearScreen(e){this.ok&&(this.dropScreen(this.screens[e]),this.screens[e]=null)}dropScreen(e){e&&(this.gl.deleteTexture(e.sharp),this.drop(e.near),this.drop(e.far))}patchScreen(e,n,o,a){if(!this.ok)return;let s=this.screens[e];if(!s)return;let{w:h,h:u}=rr(n);if(o<0||a<0||o+h>s.w||a+u>s.h)return;let l=this.gl;l.bindTexture(l.TEXTURE_2D,s.sharp),l.pixelStorei(l.UNPACK_PREMULTIPLY_ALPHA_WEBGL,!1),l.texSubImage2D(l.TEXTURE_2D,0,o,a,l.RGBA,l.UNSIGNED_BYTE,n),l.generateMipmap(l.TEXTURE_2D)}reblur(e){if(!this.ok)return;let n=this.screens[e];n&&(n.near=this.blurred(n.sharp,n.w,n.h,nn,n.near),n.far=this.blurred(n.sharp,n.w,n.h,Math.max(this.farBlur,nn),n.far))}setBlur(e){if(!(!this.ok||e===this.farBlur)){this.farBlur=e;for(let n of[this.screens.content,this.screens.revealed])n&&(n.far=this.blurred(n.sharp,n.w,n.h,Math.max(e,nn),n.far))}}clear(){if(!this.ok)return;let e=this.gl;e.bindFramebuffer(e.FRAMEBUFFER,null),e.viewport(0,0,this.canvas.width,this.canvas.height),e.clearColor(0,0,0,0),e.clear(e.COLOR_BUFFER_BIT)}blankTexture(){if(!this.blank){let e=this.gl;this.blank=e.createTexture(),e.bindTexture(e.TEXTURE_2D,this.blank),e.texImage2D(e.TEXTURE_2D,0,e.RGBA,1,1,0,e.RGBA,e.UNSIGNED_BYTE,new Uint8Array(4)),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MIN_FILTER,e.NEAREST),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MAG_FILTER,e.NEAREST)}return this.blank}render(e,n,o,a,s={}){if(!this.ok)return;let h=this.screens.content;if(!h&&!this.alpha)return;if(!e&&this.alpha){this.clear();return}let u=s.same?h:this.screens.revealed??h,l=this.gl,c=this.canvas.width,p=this.canvas.height;l.bindFramebuffer(l.FRAMEBUFFER,null),l.viewport(0,0,c,p),l.disable(l.BLEND);let f=this.main;l.useProgram(f.p);let M=h?null:this.blankTexture();for(let T=0;T<6;T++){let m=T<3?h:u,F=m?T%3===0?m.sharp:T%3===1?m.near.tex:m.far.tex:M;l.activeTexture(l.TEXTURE0+T),l.bindTexture(l.TEXTURE_2D,F),l.uniform1i(f.loc(mo[T]),T)}l.uniform2f(f.loc("uSize"),this.sizePt.w,this.sizePt.h),l.uniform2f(f.loc("uPx"),c,p);let S=!!e;if(l.uniform1i(f.loc("uLive"),S?1:0),!e){l.uniform1i(f.loc("uRevealed"),0),this.quadDraw(f);return}let R=h?Math.min(Math.max(s.gain??1,0),1):0,L=e.energy*R,G=e.gravity*R,B=this.field;B[0]=e.ox,B[1]=e.oy,B[2]=e.spine,B[3]=e.radius,B[4]=e.squash,B[5]=e.time,B[6]=L,B[7]=e.swell,B[8]=e.width,B[9]=e.height,B[10]=G,B[11]=e.glow,B[12]=e.clearRadius,B[13]=e.rim,B[14]=e.tilt,B[15]=e.ring?1:0,B[16]=e.hold,B[17]=e.launched?1:0,B[18]=e.hairClearRadius,l.uniform1fv(f.loc("uF"),B);let E=L>0;l.uniform1i(f.loc("uContent"),e.hasCleared?0:1),l.uniform1i(f.loc("uRevealed"),e.launched?1:0),l.uniform1i(f.loc("uLens"),E||G>0?1:0),l.uniform1i(f.loc("uSame"),s.same||u===h?1:0),l.uniform1i(f.loc("uRound"),s.round?1:0),l.uniform1f(f.loc("uFloor"),Math.min(Math.max(s.floor??(this.alpha?0:1),0),1)),l.uniform1f(f.loc("uRelease"),Math.max(s.release??0,0)),l.uniform1f(f.loc("uAmplitude"),n.amplitude),l.uniform1f(f.loc("uLensWidth"),n.lensWidth),l.uniform1f(f.loc("uAberration"),n.aberration),l.uniform1f(f.loc("uBlur"),E?Math.max(n.blur,nn):0),l.uniform1f(f.loc("uBlurAhead"),n.blurAhead),l.uniform1f(f.loc("uBlurBehind"),n.blurBehind),l.uniform1f(f.loc("uNear"),nn);let y=Math.min(n.palette.colors.length,9);if(this.palKey!==n.palette){this.palKey=n.palette;for(let T=0;T<y;T++)this.pal.set(Xn(n.palette.colors[T]),T*3);this.ahead.set(Xn(n.palette.ahead)),this.behind.set(Xn(n.palette.behind))}if(l.uniform3fv(f.loc("uPal"),this.pal),l.uniform1i(f.loc("uPalCount"),Math.max(y,1)),l.uniform3fv(f.loc("uAhead"),this.ahead),l.uniform3fv(f.loc("uBehind"),this.behind),l.uniform1f(f.loc("uLead"),n.lead),l.uniform1f(f.loc("uTail"),n.tail),l.uniform1f(f.loc("uStrength"),n.strength),l.uniform1f(f.loc("uRimWidth"),n.rimWidth),l.uniform1f(f.loc("uRimSoftness"),n.rimSoftness),l.uniform1f(f.loc("uCorner"),n.cornerRadius),l.uniform1f(f.loc("uUneven"),n.rimUnevenness),l.uniform1f(f.loc("uPulse"),n.rimPulse),l.uniform1f(f.loc("uHairW"),n.hairlineWidth),l.uniform1f(f.loc("uHairO"),n.hairlineOpacity),l.uniform1f(f.loc("uHairWhite"),n.hairlineWhite),l.uniform3fv(f.loc("uLumps"),o),this.quadDraw(f),a&&a.count>0){let T=this.dot;l.enable(l.BLEND),l.blendFunc(l.ONE,l.ONE_MINUS_SRC_ALPHA),l.useProgram(T.p),l.uniform2f(T.loc("uSize"),this.sizePt.w,this.sizePt.h);let m=c/this.sizePt.w;l.uniform1f(T.loc("uScale"),m),l.uniform1f(T.loc("uPoint"),Math.ceil((n.particleSize+1)*m)+2),l.bindBuffer(l.ARRAY_BUFFER,this.dots),this.dotsSize<a.data.length&&(l.bufferData(l.ARRAY_BUFFER,a.data.byteLength,l.DYNAMIC_DRAW),this.dotsSize=a.data.length),l.bufferSubData(l.ARRAY_BUFFER,0,a.data,0,a.count*3),l.enableVertexAttribArray(0),l.vertexAttribPointer(0,3,l.FLOAT,!1,0,0),l.drawArrays(l.POINTS,0,a.count),l.disable(l.BLEND)}}prime(e,n,o,a,s={}){if(!this.ok)return;let h=this.gl;h.enable(h.SCISSOR_TEST),h.scissor(0,0,1,1),this.render(e,n,o,a,s),h.disable(h.SCISSOR_TEST),this.clear()}dispose(){if(!this.ok)return;let e=this.gl;this.dropScreen(this.screens.content),this.dropScreen(this.screens.revealed),this.screens={content:null,revealed:null},this.blank&&e.deleteTexture(this.blank),this.blank=null;for(let n of this.scratches.values())this.drop(n);this.scratches.clear();for(let n of[this.main,this.blur,this.copy,this.dot])e.deleteProgram(n.p);e.deleteBuffer(this.quad),e.deleteBuffer(this.dots)}}});var wr={};kr(wr,{SWEEP:()=>Tt,SWEEP_CSS:()=>sr,pullPage:()=>Ro,sweepFrom:()=>jn,sweepPage:()=>gr,warmSweep:()=>br});function lr(){if(bn!==void 0)return bn;bn=null;let t=document.createElement("canvas"),e=t.getContext("webgl",{alpha:!0,antialias:!1,premultipliedAlpha:!0});if(!e)return null;let n=(l,c)=>{let p=e.createShader(l);return p?(e.shaderSource(p,c),e.compileShader(p),p):null},o=n(e.VERTEX_SHADER,go),a=n(e.FRAGMENT_SHADER,bo),s=e.createProgram();if(!o||!a||!s)return null;if(e.attachShader(s,o),e.attachShader(s,a),e.linkProgram(s),!e.getProgramParameter(s,e.LINK_STATUS))return console.warn("[sweep] the band shader failed to compile",e.getShaderInfoLog(a)),null;e.useProgram(s),e.bindBuffer(e.ARRAY_BUFFER,e.createBuffer()),e.bufferData(e.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),e.STATIC_DRAW);let h=e.getAttribLocation(s,"a");e.enableVertexAttribArray(h),e.vertexAttribPointer(h,2,e.FLOAT,!1,0,0);let u={};for(let l of["uRes","uTime","uProgress","uAlpha","uTight","uTravel","uHue","uBrightness","uSwell","uCurve","uCenter","uFrom","uOrigin","uEdge","uWake","uLine","uDots","uDpr","uLinger","uUnder","uUnderR","uUnderA","uDusk","uTones","uStops","uC0","uC1","uC2","uC3","uPalA","uPalB","uPalC","uPalD"])u[l]=e.getUniformLocation(s,l);return t.setAttribute("aria-hidden","true"),t.setAttribute("data-glass-skip",""),t.setAttribute("data-sweep-band",""),t.style.cssText="position:fixed;left:0;top:0;z-index:2147483000;pointer-events:none;margin:0",t.addEventListener("webglcontextlost",()=>{t.remove(),bn=void 0}),ur(),bn={canvas:t,gl:e,at:u,hue:Math.random()*.4,born:performance.now()},bn}function ur(){if(document.querySelector("style[data-sweep-css]"))return;let t=document.createElement("style");t.setAttribute("data-sweep-css",""),t.textContent=sr,document.head.appendChild(t)}function Kn(t){let e=document.createTreeWalker(document.documentElement,NodeFilter.SHOW_ELEMENT),n=e.nextNode();for(;n;){let o=!0;if(!t.has(n)&&!n.hasAttribute("data-glass-gather")&&!n.hasAttribute("data-sweep-band")){let a=getComputedStyle(n),s=a.getPropertyValue("view-transition-name");s&&s!=="none"&&(n.setAttribute("data-sweep-unnamed",""),t.add(n)),o=a.display!=="none"}n=o?e.nextNode():wo(e)}}function wo(t){do if(t.nextSibling())return t.currentNode;while(t.parentNode());return null}function cr(t){for(let e of t)e.removeAttribute("data-sweep-unnamed");t.clear()}function dr(){if(An!==void 0)return An;An=null;let t=document.createElement("canvas"),e=new $n(t,{alpha:!0});if(!e.ok)return null;t.setAttribute("aria-hidden","true"),t.setAttribute("data-glass-skip",""),t.setAttribute("data-sweep-band",""),t.style.cssText="position:fixed;left:0;top:0;z-index:2147483000;pointer-events:none;margin:0";let n=()=>{let a=document.createElement("canvas");return a.setAttribute("aria-hidden","true"),a.setAttribute("data-glass-skip",""),a.style.cssText="position:fixed;left:0;top:0;width:0;height:0;visibility:hidden;pointer-events:none",a},o={canvas:t,renderer:e,pictures:[n(),n()],cut:null};t.addEventListener("webglcontextlost",()=>{t.remove();for(let a of o.pictures)a.remove();An=void 0}),ur();try{let a=document.createElement("style");a.setAttribute("data-sweep-cut",""),document.head.appendChild(a);let s=a.sheet;s&&(s.insertRule("html[data-sweep]::view-transition-old(root) {}",0),s.insertRule("html[data-sweep]::view-transition-new(sweep-lean) {}",1),o.cut=[s.cssRules[0],s.cssRules[1]])}catch{}return An=o,o}function So(t,e){if(t){let[o,a,s,h]=[0,1,2,3].map(u=>Mo(t[u%t.length]));return{colors:[a,s,o,h,a,Vn(s,h,.5),Vn(a,o,.5)],ahead:h,behind:o}}let n=o=>[0,1,2].map(a=>D(e.a[a]+e.b[a]*Math.cos(2*Math.PI*(e.c[a]*o+e.d[a])))*255);return{colors:[0,1,2,3,4,5,6].map(o=>n(o/7)),ahead:Vn(n(.2),[255,255,255],.45),behind:Vn(n(.7),[0,0,0],.3)}}function Eo({point:t,keep:e,under:n,span:o,above:a,work:s,change:h,S:u,from:l,colors:c,taken:p,engine:f,w:M}){Ht=!0;let S=e instanceof HTMLElement?e:null,R=S?.contains(document.activeElement)?document.activeElement:null;S&&(S.inert=!0);let L=()=>{!S||!S.inert||(S.inert=!1,R?.isConnected&&document.activeElement===document.body&&R.focus({preventScroll:!0}))},{canvas:G,renderer:B,pictures:E}=M,y=document.documentElement,T=innerWidth,m=innerHeight,F=p?.lean.canvas.isConnected?p:null,U=F?F.lean:wa(t,o,e,a),O=F?.gather??0,q=F?.haze??0,ee=pr(e,t,u.sink,O),ue=()=>u.beat>0?wn(u.beat):void 0,_=l==="center",K=_?"center":l==="left"||l==="right"?"horizontal":"vertical",he=l==="right",Z=l==="top",H=D(Math.sqrt(T*m/xo),.6,2.2),ce=T/H,be=m/H,X=Za(K),re=X;for(let[C,J]of Object.entries({...yo,...u.wave}))typeof J=="number"&&Number.isFinite(J)&&(re[C]=J);X.palette=So(c,u.palette),X.cornerRadius=0,X.hairlineWidth/=Math.sqrt(H),X.particleSize/=Math.sqrt(H);let me=ha(X),ze=tr(X),I={data:new Float32Array(ze.length*3),count:0},oe=ma(),pe={x:0,y:0,a:0},w=_&&n?.isConnected?n.getBoundingClientRect():null,le=he?T-t.x:t.x,j=Z?m-t.y:t.y,se;if(_)se=w&&w.width>0?{x:w.left,y:w.top,w:w.width,h:w.height}:{x:le-29*H,y:j-29*H,w:58*H,h:58*H};else if(K==="horizontal"){let C=Math.min(m*.5,240*H);se={x:-20*H,y:j-C/2,w:40*H,h:C}}else{let C=Math.min(T-48*H,345*H);se={x:le-C/2,y:m-20*H,w:C,h:40*H}}let _e={x:se.x/H,y:se.y/H,w:se.w/H,h:se.h/H},ie=Math.min(2,devicePixelRatio||1,Math.sqrt(vo/(T*m))),Ve=Math.max(1,Math.round(T*ie)),Ye=Math.max(1,Math.round(m*ie)),at=C=>C.hasAttribute("data-glass-skip")||C===e,Rt=(C,J)=>{let Y=E[C];Y.isConnected||document.body.appendChild(Y),(Y.width!==Ve||Y.height!==Ye)&&(Y.width=Ve,Y.height=Ye);let de=Y.getContext("2d");return de?(de.setTransform(he?-ie:ie,0,0,Z?-ie:ie,he?Ve:0,Z?Ye:0),de.globalAlpha=1,de.fillStyle=mn(document.body),de.fillRect(0,0,T,m),Zt(de,document.body,{origin:{left:0,top:0},region:{left:0,top:0,right:T,bottom:m},skip:at}),B.setScreen(Y,ce,be,X.blur,J),!0):!1};G.width=Ve,G.height=Ye,G.style.width=`${T}px`,G.style.height=`${m}px`,G.style.transform=he||Z?`scale(${he?-1:1}, ${Z?-1:1})`:"",B.clear();let mt=(C=0,J=0)=>{let Y=oe.radius-gn;if(Y<=0)return"none";let de=[],Ee=($,ae)=>de.push(`${($-C).toFixed(1)}px ${(ae-J).toFixed(1)}px`);for(let[$,ae]of[[-.02,-.02],[1.02,-.02],[1.02,1.02],[-.02,1.02],[-.02,-.02]])Ee($*T,ae*m);let we=Math.cos(oe.tilt),ne=Math.sin(oe.tilt);for(let $=0;$<=56;$++){let ae=$/56*Math.PI*2,Re=((Math.cos(ae)>=0?oe.spine:-oe.spine)+Y*Math.cos(ae))/oe.squash,et=Y*Math.sin(ae),_t=(oe.ox+we*Re-ne*et)*H,Bt=(oe.oy+ne*Re+we*et)*H;Ee(he?T-_t:_t,Z?m-Bt:Bt)}return`polygon(evenodd, ${de.join(", ")})`},Ft=gn+X.swell+12,fe="waiting",ye=performance.now(),Q=0,Ce=0,Se=0,Ke=1,Pe={gather:O,haze:q},Oe=!1,Je=null,je=null,Me=new Set,Qe=()=>{for(let C of M.cut??[])C.style.clipPath=""},Ne=()=>{let C=!!Je&&!oe.hasCleared;Je?.skipTransition(),U?.end(),U=null,L(),C&&Oe&&(Oe=!1,Rt(1,"content"))},Ie=C=>{Ne(),C instanceof PointerEvent&&C.isPrimary&&C.button===0&&mr(C)},We=()=>{Je=null,je?.cancel(),je=null,Qe();for(let C of Yn)removeEventListener(C,Ie,!0);y.removeAttribute("data-sweep"),cr(Me),e?.removeAttribute("data-sweep-kept"),fe==="run"&&Ne()},Ge=()=>{Se=performance.now(),Ke=Pe.gather,fe="run"},bt=C=>C.catch(()=>{}).then(()=>{Ne(),Oe=!1,Rt(0,"content"),requestAnimationFrame(Ge)}),kt=()=>{fe="turn",U?.still(),Rt(0,"content"),document.body.appendChild(G),Kn(Me),y.setAttribute("data-sweep",""),w&&e?.setAttribute("data-sweep-kept","");let C=Promise.resolve(),J=!1,Y=document.startViewTransition(async()=>{C=Promise.resolve().then(h),J=!await Promise.race([C.then(()=>!0,()=>!0),wn(ir).then(()=>!1)]),J||(Oe=Rt(1,"revealed"),Kn(Me))});Je=Y,Y.finished.catch(()=>{}).then(We),Y.ready.then(()=>{if(J){Y.skipTransition(),bt(C);return}if(w)try{je=y.animate({opacity:[1,0]},{duration:1e3,fill:"both",easing:"linear",pseudoElement:"::view-transition-old(sweep-keep)"}),je.pause()}catch{}for(let de of Yn)addEventListener(de,Ie,{capture:!0,passive:!0});Ge()},()=>{bt(C)})},Ct=()=>{U?.end(),U=null,ee.end(),Je?.skipTransition(),Qe(),B.lost||B.clear(),G.remove(),Ht=!1,L()};Promise.all([s,wn(u.gather)]).then(ue).then(()=>{Q=performance.now(),Ce=Pe.gather,fe="snap"},Ct);let Ze=w?Math.max(...[w.left,w.right].flatMap(C=>[w.top,w.bottom].map(J=>Math.hypot(C-(w.left+w.width/2),J-(w.top+w.height/2))))):0;return f.drive(()=>{if(!Ht)return!1;let C=performance.now(),{gather:J,haze:Y}=Pe;if(fe==="waiting"||fe==="snap"){let de=D((C-ye)/(u.gather+u.beat));if(J=O+Math.max(0,u.hold-O)*Et(de)*de,Y=q,fe==="snap"){let Ee=Math.max(u.strike,Ce),we=Ee>0?u.snap*(1-Ce/Ee):0,ne=we>0?D((C-Q)/we):1;if(J=Ce+(Ee-Ce)*hr(ne),Y=q+(1-q)*Et(ne),ne>=1)return Pe={gather:J,haze:Y},U?.lean(J,Y),ee.to(J),kt(),!0}}else if(fe==="run"){if(B.lost)return Ct(),!1;let de=C-Se,Ee=D(de/(me*1e3)),we=Math.max(0,1-de/Math.max(1,u.letGo))**2;if(J=Ke*we,Y=Math.min(1,Ke)*we,Ee>=1)return Ct(),!1;if(Qa(Ee,_e,ce,be,X,null,oe),Je){if(oe.hasCleared)Ne();else if(M.cut){M.cut[0].style.clipPath=mt();let $=U?.canvas.getBoundingClientRect();M.cut[1].style.clipPath=$?mt($.left,$.top):""}je&&(je.currentTime=Et(D((oe.radius*H-Ze-24)/(.3*m)))*1e3)}let ne=0;for(let $ of ze)nr($,oe,_e,X,pe),!(pe.a<=.002)&&(I.data[ne*3]=pe.x,I.data[ne*3+1]=pe.y,I.data[ne*3+2]=Math.floor($.size*10)+Math.min(pe.a,.999),ne++);I.count=ne,B.setSize(ce,be),B.setBlur(X.blur),B.render(oe,X,er(Ee*me,ce,be,0,X.rimPulse),I,{floor:0,gain:1,round:!0,same:!Oe,release:Oe?Ft:0})}return Pe={gather:J,haze:Y},U?.lean(J,Y),ee.to(J),!0}),!0}function mr(t){let e=a=>{if(o(),a.target!==document.documentElement)return;let s=document.elementFromPoint(t.clientX,t.clientY);!(s instanceof HTMLElement)||s===document.documentElement||(a.stopImmediatePropagation(),s.closest("a[href], button, input, select, textarea, summary, [tabindex]")?.focus({preventScroll:!0}),s.click())},n=setTimeout(()=>o(),1500),o=()=>{clearTimeout(n),removeEventListener("click",e,!0)};addEventListener("click",e,!0)}function To({zone:t,along:e,lag:n,center:o,sideways:a,far:s}){let l=n+t,c=Math.ceil((l+t+1.5*e)/4),p=c*4,f=document.createElement("canvas");f.width=a?c:96,f.height=a?96:c;let M=f.getContext("2d");if(!M)return null;let S=M.createImageData(f.width,f.height);for(let G=0;G<96;G++){let B=D(((G+.5)/96-o)/.5,-1,1),E=l-n*B*B;for(let y=0;y<c;y++){let T=D(((y+.5)*4-E+t)/(2*t)),m=s?c-1-y:y;S.data[(a?G*f.width+m:m*f.width+G)*4+3]=Math.round(255*T*T*(3-2*T))}}M.putImageData(S,0,0);let R=f.toDataURL("image/png"),L=new Image;return L.src=R,L.decode?.().catch(()=>{}),{url:R,length:p,crest:l,read:L}}function pr(t,e,n,o){let a=n>0&&t instanceof HTMLElement?t:null;if(!a)return{to:u=>{},end:()=>{}};let s=a.getBoundingClientRect(),h={origin:a.style.transformOrigin,transform:a.style.transform};return a.style.transformOrigin=`${e.x-s.left}px ${e.y-s.top}px`,{to:u=>{a.style.transform=`scale(${(1/(1+n*Ae.pull*Math.max(0,u-o))).toFixed(4)})`},end:()=>{a.style.transformOrigin=h.origin,a.style.transform=h.transform}}}function gr({at:t,keep:e,under:n=e,span:o,above:a,tune:s,work:h,change:u,...l}){let c={...Tt,...s},p=l.from??c.from,f=l.colors!==void 0?l.colors:c.colors,M=an;an=null;let S=ba()&&!Ht?Wt():null,R=S&&c.look==="wave"?dr():null;if(S&&R)return Eo({point:t,keep:e,under:n,span:o,above:a,work:h,change:u,S:c,from:p,colors:f?.length?f:null,taken:M,engine:S,w:R});let L=S&&lr();if(!S||!L)return M?.lean.end(),!1;Ht=!0;let G=e instanceof HTMLElement?e:null,B=G?.contains(document.activeElement)?document.activeElement:null;G&&(G.inert=!0);let{canvas:E,gl:y,at:T}=L,m=document.documentElement,F=innerWidth,U=innerHeight,O=Math.min(2,devicePixelRatio||1),q=M?.lean.canvas.isConnected?M:null,ee=q?q.lean:wa(t,o,e,a),ue=q?.gather??0,_=q?.haze??0,K=pr(e,t,c.sink,ue),he=()=>c.beat>0?wn(c.beat):void 0,Z=f?.length?f:null,H=p==="center",ce=p==="left"||p==="right",be=p==="bottom"||p==="right",X=c.wake>0&&!!Z,re=Math.max(.2,c.linger),me=X?re:Math.max(.2,Math.sqrt(4.6/c.tight)),ze=Math.hypot(Math.max(t.x,F-t.x),Math.max(t.y,U-t.y))/U,I=H?{start:0,end:ze+me}:{start:-.2,end:1+me+c.curve},oe=D(ce?t.y/U:t.x/F),pe=(C,J)=>{let Y=be?1-J:J;return ce?[Y*F,C*U]:[C*F,Y*U]},w=(C,J=0,Y=0)=>{let de=I.start+(I.end-I.start)*C,Ee=[],we=(ne,$)=>Ee.push(`${(ne-J).toFixed(1)}px ${($-Y).toFixed(1)}px`);if(H){let ne=[[-.02,-.02],[1.02,-.02],[1.02,1.02],[-.02,1.02],[-.02,-.02]];for(let[$,ae]of ne)we($*F,ae*U);for(let $=0;$<=48;$++){let ae=$/48*Math.PI*2;we(t.x+Math.cos(ae)*de*U,t.y+Math.sin(ae)*de*U)}return`polygon(evenodd, ${Ee.join(", ")})`}for(let ne=0;ne<=32;ne++){let $=-.02+1.04*ne/32,ae=D(($-oe)/.5,-1,1);we(...pe($,de-c.curve*ae*ae))}return we(...pe(1.02,de+3)),we(...pe(-.02,de+3)),`polygon(${Ee.join(", ")})`},le=ce?F:U,j=H?0:Math.max(0,c.soft)*.5*le/Math.sqrt(c.tight),se=j>0?To({zone:j,along:le,lag:c.curve*le,center:oe,sideways:ce,far:be}):null,_e=((H?ze:1+c.curve+j/le)-I.start)/(I.end-I.start);E.width=Math.round(F*O),E.height=Math.round(U*O),E.style.width=`${F}px`,E.style.height=`${U}px`,y.viewport(0,0,E.width,E.height),y.uniform2f(T.uRes,E.width,E.height),y.uniform1f(T.uTight,c.tight),y.uniform2f(T.uTravel,I.start,I.end),y.uniform1f(T.uHue,L.hue),y.uniform1f(T.uBrightness,m.getAttribute("data-theme")==="dark"?c.dim:c.brightness),y.uniform1f(T.uSwell,c.swell),y.uniform1f(T.uCurve,c.curve),y.uniform1f(T.uCenter,oe),y.uniform1f(T.uFrom,po.indexOf(p)),y.uniform2f(T.uOrigin,t.x*O,t.y*O),y.uniform1f(T.uEdge,c.edge*O),y.uniform1f(T.uTones,c.tones),y.uniform1f(T.uWake,c.wake*O),y.uniform1f(T.uLine,Math.max(.5,c.line)*O),y.uniform1f(T.uDots,c.dots),y.uniform1f(T.uDpr,O),y.uniform1f(T.uLinger,re);let ie=H&&n?n.getBoundingClientRect():null,Ve=()=>{let C=n?.isConnected?n.getBoundingClientRect():null;if(!n||!C||C.width<=0)return;let J=Math.min(C.width/2,C.height/2,parseFloat(getComputedStyle(n).borderTopLeftRadius)||0);y.uniform4f(T.uUnder,(C.left+C.width/2)*O,(C.top+C.height/2)*O,C.width/2*O,C.height/2*O),y.uniform1f(T.uUnderR,J*O)};y.uniform4f(T.uUnder,0,0,0,0),ie&&Ve();let Ye=ie?Math.max(Math.hypot(ie.left-t.x,ie.top-t.y),Math.hypot(ie.right-t.x,ie.top-t.y),Math.hypot(ie.left-t.x,ie.bottom-t.y),Math.hypot(ie.right-t.x,ie.bottom-t.y)):0,at=[(Ye+24)/(I.end*U),(Ye+24)/(I.end*U)+.3/I.end].map(C=>D(C,0,.98)),Rt=C=>1-Et(D((C-at[0])/Math.max(.001,at[1]-at[0])));if(y.uniform1f(T.uStops,Z?1:0),Z)for(let C=0;C<4;C++)y.uniform3f(T[`uC${C}`],...fr(Z[C%Z.length]));let{a:mt,b:Ft,c:fe,d:ye}=c.palette;y.uniform3f(T.uPalA,mt[0],mt[1],mt[2]),y.uniform3f(T.uPalB,Ft[0],Ft[1],Ft[2]),y.uniform3f(T.uPalC,fe[0],fe[1],fe[2]),y.uniform3f(T.uPalD,ye[0],ye[1],ye[2]),y.clearColor(0,0,0,0),y.clear(y.COLOR_BUFFER_BIT),document.body.appendChild(E);let Q=c.hold>=c.strike,Ce="waiting",Se=performance.now(),Ke=0,Pe=0,Oe=0,Je=1,je=1,Me={gather:ue,haze:_,progress:0,strength:0},Qe=null,Ne=[],Ie=new Set,We=()=>{Qe?.skipTransition(),ee?.end(),ee=null},Ge=C=>{We(),C instanceof PointerEvent&&C.isPrimary&&C.button===0&&mr(C)},bt=()=>{Qe=null;for(let C of Ne)C.cancel();Ne=[];for(let C of Yn)removeEventListener(C,Ge,!0);m.removeAttribute("data-sweep"),cr(Ie),e?.removeAttribute("data-sweep-kept"),Ce==="run"&&We()},kt=()=>{Oe=performance.now(),Je=Me.strength,je=Me.gather,Ce="run"},Ct=()=>{Ce="turn",ee?.still(),Kn(Ie),m.setAttribute("data-sweep",""),ie&&e?.setAttribute("data-sweep-kept","");let C=Promise.resolve(),J=!1,Y=document.startViewTransition(async()=>{C=Promise.resolve().then(u),J=!await Promise.race([C.then(()=>!0,()=>!0),wn(ir).then(()=>!1)]),J||Kn(Ie)});Qe=Y,Y.finished.catch(()=>{}).then(bt),Y.ready.then(()=>{if(J){Y.skipTransition(),C.catch(()=>{}).then(()=>{We(),requestAnimationFrame(kt)});return}let de=($,ae=0,Re=0)=>{try{let et=m.animate({clipPath:[w(0,ae,Re),w(1,ae,Re)]},{duration:1e3,fill:"both",easing:"linear",pseudoElement:$});et.pause(),Ne.push(et)}catch{}},Ee=($,ae=0,Re=0)=>{if(!se)return!1;try{let et=Te=>{let ct=(I.start+(I.end-I.start)*Te)*le-se.crest,rt=be?le-ct-se.length:ct;return ce?`${(rt-ae).toFixed(1)}px ${-Re}px`:`${-ae}px ${(rt-Re).toFixed(1)}px`},_t=ce?`${se.length}px ${U}px`:`${F}px ${se.length}px`,Bt=`url("${se.url}")`,rn=m.animate({maskImage:[Bt,Bt],maskSize:[_t,_t],maskRepeat:["no-repeat","no-repeat"],maskPosition:[et(0),et(1)]},{duration:1e3,fill:"both",easing:"linear",pseudoElement:$});return rn.pause(),Ne.push(rn),!0}catch{return!1}},we=($,ae=0,Re=0)=>{Ee($,ae,Re)||de($,ae,Re)};we("::view-transition-old(root)");let ne=ee?.canvas.getBoundingClientRect();if(ne&&we("::view-transition-new(sweep-lean)",ne.left,ne.top),ie)try{let $=m.animate({opacity:[1,1,0,0],offset:[0,at[0],at[1],1]},{duration:1e3,fill:"both",easing:"linear",pseudoElement:"::view-transition-old(sweep-keep)"});$.pause(),Ne.push($)}catch{}for(let $ of Yn)addEventListener($,Ge,{capture:!0,passive:!0});kt()},()=>C.catch(()=>{}).then(()=>{We(),kt()}))},Ze=()=>{ee?.end(),ee=null,K.end(),Qe?.skipTransition(),E.remove(),Ht=!1,G&&(G.inert=!1,B?.isConnected&&document.activeElement===document.body&&B.focus({preventScroll:!0}))};return Promise.all([h,wn(c.gather)]).then(he).then(()=>{Ke=performance.now(),Pe=Me.gather,Ce="snap"},Ze),S.drive(()=>{if(!Ht)return!1;let C=performance.now(),{gather:J,haze:Y,progress:de,strength:Ee}=Me,we={along:0,ring:0};if(Ce==="waiting"||Ce==="snap"){let ne=D((C-Se)/(c.gather+c.beat));if(J=ue+Math.max(0,c.hold-ue)*Et(ne)*ne,Y=Q?Math.max(_,Math.min(1,J)):_,Ee=(Q?1:.55)*Et(ne),de=c.peek*Et(ne),Ce==="snap"){let $=Math.max(c.strike,Pe),ae=$>0?c.snap*(1-Pe/$):0,Re=ae>0?D((C-Ke)/ae):1;J=Pe+($-Pe)*hr(Re),Y=_+(1-_)*Et(Re),Ee=Math.max(Ee,Et(Re)),Re>=1&&Ct()}}else if(Ce==="run"){let ne=C-Oe,$=D(ne/c.run),ae=Math.max(0,1-ne/c.release)**2;J=je*ae,Y=Math.min(1,je)*ae;let Re=c.rippleRun>0?D(ne/c.rippleRun):1;we={along:Ae.peek+(1-Ae.peek)*(1-(1-Re)**2.4),ring:c.ripple*(1-Re)**1.2*Et(D(ne/c.ramp))},de=c.peek+(1-c.peek)*(1-(1-$)**2.4),Ee=(X?1-Et(D(($-.7)/.3)):(1-$)**1.2)*(Je+(1-Je)*Et(D(ne/c.ramp)));for(let et of Ne)et.currentTime=D(de)*1e3;if(Qe&&de>=_e&&We(),$>=1)return Ze(),!1}return Me={gather:J,haze:Y,progress:de,strength:Ee},ee?.lean(J,Y),K.to(J),ee?.ripple(we.along,we.ring),y.uniform1f(T.uTime,(C-L.born)/1e3),y.uniform1f(T.uProgress,de),y.uniform1f(T.uAlpha,D(Ee*c.alpha,0,1.5)),y.uniform1f(T.uUnderA,Ce==="run"?Rt(de):1),y.uniform1f(T.uDusk,D(c.dusk)*D(J)),ie&&Ve(),y.clear(y.COLOR_BUFFER_BIT),y.drawArrays(y.TRIANGLE_STRIP,0,4),!0}),!0}function jn(t,e=Tt.from){let n=t.getBoundingClientRect(),o=e==="center"&&t.matches('[role="slider"]'),a={x:o?n.right-n.height/2:n.left+n.width/2,y:n.top+n.height/2},s=0;for(let p of document.querySelectorAll("[data-sweep-above]"))s=Math.max(s,p.getBoundingClientRect().bottom);let h=s<a.y?s:0,u=e==="top"?{x:a.x,y:h}:e==="bottom"?{x:a.x,y:innerHeight}:e==="left"?{x:0,y:a.y}:e==="right"?{x:innerWidth,y:a.y}:a,l=e==="center"&&s<a.y?(a.y-s)/Ae.reach:1/0,c=o&&t.querySelector('[data-glass-slide="disc"]')||t;return{at:u,keep:t.closest("[data-sweep-keep]")??t,under:c,span:Math.min(innerWidth,innerHeight,l),above:h,from:e}}function br(t,e=Tt.from){if(typeof window>"u")return()=>{};let n=0,o=0,a=!1,s=[()=>{if(!t?.isConnected)return;let{at:l,keep:c,span:p,above:f}=jn(t,e);$a(l,{span:p??Math.min(innerWidth,innerHeight),keep:c,above:f,skip:c&&(M=>M===c)})},()=>{Tt.look==="wave"&&dr()?null:lr()}],h=()=>{if(a)return;let l=!Ht&&!an&&ba()&&Wt()?s.shift():void 0;if(l){try{l()}catch{}s.length&&u()}},u=()=>{typeof requestIdleCallback=="function"?o=requestIdleCallback(h,{timeout:2e3}):n=window.setTimeout(h,120)};return u(),()=>{a=!0,window.clearTimeout(n),o&&typeof cancelIdleCallback=="function"&&cancelIdleCallback(o)}}function Ro(t,e=Tt.from){let n=!1,o=!1,a=null,s=()=>{},h=()=>{},u=typeof window<"u"&&Tt.warm>0?window.setTimeout(()=>{h=br(t,e)},Tt.warm):0,l=()=>{window.clearTimeout(u),h()},c=()=>{a&&an===a&&(an=null,a.lean.end()),a=null},p=()=>{if(a&&an!==a)a=null;else{let L=D(Number(t.getAttribute("aria-valuenow"))/100||0);if(!a&&L>0&&Tt.drag>0){let{at:G,keep:B,span:E,above:y}=jn(t,e),T=wa(G,E,B,y);T?a=an={lean:T,gather:0,haze:0}:n=!1}if(a&&(L<=0&&!n||!a.lean.canvas.isConnected)&&(c(),n=!1),a){let G=L**Math.max(.05,Tt.dragCurve);return a.gather=Tt.drag*G,a.haze=Tt.dragHaze*G,a.lean.lean(a.gather,a.haze),!0}if(n)return!0}return o=!1},f=()=>{if(n=!0,l(),o||!ba()||Ht)return;let L=Wt();L&&(o=!0,s=L.drive(p))},M=()=>{n=!1},S=["pointerdown","keydown"],R=["pointerup","pointercancel","keyup","blur"];for(let L of S)t.addEventListener(L,f);for(let L of R)t.addEventListener(L,M);return()=>{for(let L of S)t.removeEventListener(L,f);for(let L of R)t.removeEventListener(L,M);l(),s(),c()}}var po,Tt,sr,ir,Yn,go,bo,bn,An,xo,vo,yo,Mo,Vn,Et,hr,fr,wn,Ht,ba,wa,an,xa=cn(()=>{Un();Nn();ca();pa();or();po=["top","bottom","left","right","center"],Tt={look:"wave",wave:{},letGo:240,from:"top",colors:null,edge:0,tones:1,soft:0,dusk:0,wake:600,line:30,dots:.5,linger:.5,drag:.2,dragCurve:3,dragHaze:1,warm:3e3,gather:1500,hold:1.35,strike:1.8,sink:0,beat:0,snap:700,ripple:1,rippleRun:900,release:1200,run:1700,ramp:140,peek:.08,tight:15,curve:.4,alpha:1.1,brightness:1.8,dim:1.8,swell:.3,palette:{a:[.3868,.4775,.9051],b:[.3987,.2431,.0931],c:[.5,.5,.5],d:[.4333,.0268,.7671]}},sr=`
html[data-sweep] { view-transition-name: root !important; }
html[data-sweep] [data-sweep-unnamed] { view-transition-name: none !important; }
html[data-sweep] [data-glass-gather] { view-transition-name: sweep-lean !important; }
html[data-sweep] [data-sweep-band] { view-transition-name: sweep-band !important; }
html[data-sweep] [data-sweep-kept] { view-transition-name: sweep-keep !important; }
@keyframes sweep-hold { from { opacity: 1; } to { opacity: 1; } }
html[data-sweep]::view-transition { pointer-events: none; }
html[data-sweep]::view-transition-group(*) { animation: sweep-hold 86400s linear both; }
html[data-sweep]::view-transition-image-pair(*) { isolation: auto; }
html[data-sweep]::view-transition-old(*),
html[data-sweep]::view-transition-new(*) { animation: none; mix-blend-mode: normal; opacity: 1; }
html[data-sweep]::view-transition-old(root) { z-index: 2; }
html[data-sweep]::view-transition-new(root) { z-index: 1; }
html[data-sweep]::view-transition-group(sweep-lean) { z-index: 2147483645; }
html[data-sweep]::view-transition-group(sweep-band) { z-index: 2147483646; }
html[data-sweep]::view-transition-group(sweep-keep) { z-index: 2147483647; }
html[data-sweep]::view-transition-old(sweep-lean),
html[data-sweep]::view-transition-old(sweep-band),
html[data-sweep]::view-transition-old(sweep-keep) { display: none; }
html[data-sweep]::view-transition-old(sweep-keep):only-child { display: block; }
`,ir=200,Yn=["pointerdown","wheel","keydown"],go=`
attribute vec2 a;
void main() { gl_Position = vec4(a, 0.0, 1.0); }`,bo=`
precision mediump float;
uniform vec2  uRes;
uniform float uTime;
uniform float uProgress;    // 0..1 along the travel
uniform float uAlpha;
uniform float uTight;
uniform vec2  uTravel;      // where the crest starts and ends, in screens from the side it leaves
uniform float uFrom;        // 0 top, 1 bottom, 2 left, 3 right, 4 a ring from uOrigin
uniform vec2  uOrigin;      // where the ring opens, in pixels from the top left corner
uniform float uEdge;        // how far in from the edges its colour is left, in pixels (0: none)
uniform float uWake;        // how long the wake behind the front is, in pixels (0: a crest)
uniform float uLine;        // how thick the pale line at the front is, in pixels
uniform float uDots;        // how many specks of light the wake carries, 0..1
uniform float uDpr;
uniform float uLinger;      // how far past an edge the front is when its colour has gone, in screens
uniform vec4  uUnder;       // what a ring comes out from under: its centre and half size, in pixels (no size: nothing)
uniform float uUnderR;      // its corner radius, in pixels
uniform float uUnderA;      // 0..1, how much of it is still kept clear of the band
uniform float uDusk;        // 0..1, how much the page away from uOrigin darkens (while it leans in)
uniform float uTones;       // how far the colours run across the band and along it
uniform float uStops;       // 1: four colours of its own, 0: the palette
uniform vec3  uC0;
uniform vec3  uC1;
uniform vec3  uC2;
uniform vec3  uC3;
uniform float uHue;
uniform float uBrightness;
uniform float uSwell;
uniform float uCurve;       // how far the ends trail the middle, in screen heights
uniform float uCenter;      // where the curve centres, 0..1 across
uniform vec3  uPalA;
uniform vec3  uPalB;
uniform vec3  uPalC;
uniform vec3  uPalD;

#define PI 3.14159265359

vec3 pal(float t) {
  if (uStops < 0.5) return uPalA + uPalB * cos(2.0 * PI * (uPalC * t + uPalD));
  // Four colours in a ring, each run into the next.
  float f = fract(t) * 4.0;
  float k = smoothstep(0.0, 1.0, fract(f));
  if (f < 1.0) return mix(uC0, uC1, k);
  if (f < 2.0) return mix(uC1, uC2, k);
  if (f < 3.0) return mix(uC2, uC3, k);
  return mix(uC3, uC0, k);
}

// The page under the band darkens a little while it leans in, least at the point it leans towards.
vec4 dusked(vec4 c) {
  if (uDusk <= 0.0) return c;
  vec2 at = vec2(gl_FragCoord.x, uRes.y - gl_FragCoord.y);
  float near = exp(-distance(at, uOrigin) / (0.45 * min(uRes.x, uRes.y)));
  return vec4(c.rgb, c.a + (1.0 - c.a) * uDusk * (1.0 - near));
}

void main() {
  vec2 uv = gl_FragCoord.xy / uRes;
  vec2 s = vec2(uv.x, 1.0 - uv.y);   // from the top left corner
  // What a ring comes out from under is left clear: the band is drawn around it, not over it.
  float clear = 1.0;
  if (uUnder.z > 0.0) {
    vec2 q = abs(s * uRes - uUnder.xy) - uUnder.zw + uUnderR;
    float edge = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uUnderR;
    clear = mix(1.0, smoothstep(-0.5 * uDpr, 0.5 * uDpr, edge), uUnderA);
  }
  float pos = uTravel.x + uProgress * (uTravel.y - uTravel.x);
  float cross = s.x;
  float unit = uRes.y;   // what d is measured in, in pixels
  float d;
  if (uFrom > 3.5) {
    // A ring: how far out from where it opened, in screen heights.
    d = distance(s * uRes, uOrigin) / uRes.y - pos;
  } else {
    // A band: away from the side it leaves, down the screen from the top.
    bool sideways = uFrom > 1.5;
    float axis = sideways ? s.x : s.y;
    if (sideways) cross = s.y;
    if (mod(uFrom, 2.0) > 0.5) axis = 1.0 - axis;
    float shape = sideways ? uRes.x / uRes.y : uRes.y / uRes.x;
    if (sideways) unit = uRes.x;

    // The ends trail the middle on a parabola.
    float c = (cross - uCenter) / 0.5;
    float cc = clamp(c, -1.0, 1.0);
    d = axis - pos + uCurve * cc * cc;
    // Measured square to the band, not along its travel: its slanted ends would come out thinner.
    // Past the end of the curve (a band centred on something near a side of the screen runs
    // straight from there on) the measure is let go over a quarter of the screen, not at once:
    // the band would change its width along a line.
    float bend = 2.0 * uCurve * cc / 0.5 * (1.0 - smoothstep(1.0, 1.5, abs(c))) * shape;
    d /= sqrt(1.0 + bend * bend);
  }
  if (uWake > 0.5 && uStops > 0.5) {
    // A front with a wake. From the front back: a pale line, the light colour, the vivid one,
    // then the deep one thinning out; ahead of it, a faint dark haze.
    float far = d * unit;
    vec2 at = s * uRes;
    float turn = uFrom > 3.5 ? atan(at.y - uOrigin.y, at.x - uOrigin.x) / (2.0 * PI) : cross;
    float uneven = 1.0 + uTones * (sin(turn * 2.0 * PI * 3.0 + uTime * 0.6) * 0.18 + sin(turn * 2.0 * PI * 7.0 - uTime * 0.4) * 0.08);
    float b = max(-far, 0.0) / (uWake * uneven);
    float a = max(far, 0.0) / (uWake * 0.3);
    vec3 wakeCol = b < 0.07 ? mix(uC3, uC2, b / 0.07) : b < 0.22 ? mix(uC2, uC1, (b - 0.07) / 0.15) : mix(uC1, uC0, clamp((b - 0.22) / 0.4, 0.0, 1.0));
    float wakeA = step(far, 0.0) * min(0.9 * exp(-b * 4.5) + 0.35 * (1.0 - smoothstep(0.35, 1.0, b)), 1.0);
    float hazeA = step(0.0, far) * 0.45 * exp(-a * a * 1.6);
    vec3 rgb = uC0 * 0.45 * hazeA + wakeCol * wakeA;
    float alpha = hazeA + wakeA;

    // Specks of light in the wake, each in a cell of its own, coming and going.
    vec2 cell = floor(at / (16.0 * uDpr));
    float h = fract(sin(dot(cell, vec2(127.1, 311.7))) * 43758.5453);
    vec2 spot = (cell + 0.2 + 0.6 * vec2(fract(h * 17.0), fract(h * 71.0))) * 16.0 * uDpr;
    float speck = step(1.0 - uDots * 0.35, h) * (1.0 - smoothstep(0.5 * uDpr, 1.5 * uDpr, distance(at, spot)));
    speck *= (0.5 + 0.5 * sin(uTime * 3.0 + h * 40.0)) * step(far, 0.0) * (1.0 - smoothstep(0.1, 1.0, b));
    rgb = rgb * (1.0 - speck) + vec3(speck);
    alpha = alpha * (1.0 - speck) + speck;

    // The colour it leaves on the edges of the screen: pale as it arrives, then vivid, then deep, then gone.
    float behindIt = max(-d, 0.0);
    float inset = min(min(at.x, uRes.x - at.x), min(at.y, uRes.y - at.y)) / max(uEdge, 1.0);
    float age = clamp(behindIt / uLinger, 0.0, 1.0);
    vec3 rimCol = age < 0.12 ? mix(uC3, uC2, age / 0.12) : age < 0.4 ? mix(uC2, uC1, (age - 0.12) / 0.28) : mix(uC1, uC0, (age - 0.4) / 0.6);
    rimCol = mix(rimCol, uC0, clamp(inset * 0.6, 0.0, 1.0));
    float rimA = exp(-inset * inset) * smoothstep(0.0, 0.04, behindIt) * (1.0 - smoothstep(0.55, 1.0, age)) * step(0.5, uEdge);
    rgb = rgb * (1.0 - rimA) + rimCol * rimA;
    alpha = alpha * (1.0 - rimA) + rimA;

    // The line at the front, over all of it.
    float line = 0.85 * exp(-far * far / (uLine * uLine));
    rgb = rgb * (1.0 - line) + mix(uC3, vec3(1.0), 0.6) * line;
    alpha = alpha * (1.0 - line) + line;

    float k = min(uAlpha, 1.0);
    gl_FragColor = dusked(vec4(rgb * uBrightness * k, alpha * k) * clear);
    return;
  }

  float band = exp(-d * d * uTight);

  // The slope of the crest, as if it stood up from the page: the colours turn with it.
  float slope = -2.0 * d * uTight * band;
  vec3 N = normalize(vec3(0.0, -slope * 0.18, 1.0));

  // A short, faint wake behind the crest, and a halo while it is mid-screen.
  float behind = max(-d, 0.0);
  float trail = smoothstep(0.0, 0.08, behind) * (1.0 - smoothstep(0.12, 0.65, behind)) * 0.10;
  float halo = exp(-d * d * 2.5) * 0.05 * 4.0 * uProgress * (1.0 - uProgress);
  // The colour it leaves on the edges of the screen, where it has passed.
  vec2 px = s * uRes;
  float inset = min(min(px.x, uRes.x - px.x), min(px.y, uRes.y - px.y)) / max(uEdge, 1.0);
  float rim = exp(-inset * inset) * smoothstep(0.0, 0.12, behind) * step(0.5, uEdge);
  float intensity = clamp(max(band, trail) + halo * (1.0 - band) + rim, 0.0, 1.0);

  float ripple = sin(cross * 12.0 + uv.y * 3.0 + uTime * 0.40) * 0.015;
  float t = N.y * 0.08 + uv.y * 0.90 + cross * 0.16 + ripple + uHue + uTime * 0.04;
  // Several tones at once: the colours run across the band, front to back, and drift along it.
  float along = uFrom > 3.5 ? atan(s.y * uRes.y - uOrigin.y, s.x * uRes.x - uOrigin.x) / (2.0 * PI) : cross;
  t += uTones * (d * 2.4 + sin(along * 2.0 * PI * 2.0 + uTime * 0.30) * 0.14 + sin(along * 2.0 * PI * 5.0 - uTime * 0.22) * 0.06);
  // Neighbouring hues run into one another instead of standing in lanes (less so with tones on: they would run into one).
  float near = mix(0.18, 0.05, clamp(uTones, 0.0, 1.0));
  vec3 col = (pal(t) * 0.50 + pal(t - near) * 0.25 + pal(t + near) * 0.25) * uBrightness;

  vec3 H = normalize(normalize(vec3(0.35, 0.55, 0.9)) + vec3(0.0, 0.0, 1.0));
  float fresnel = pow(1.0 - clamp(N.z, 0.0, 1.0), 3.0);
  float spec = pow(clamp(dot(N, H), 0.0, 1.0), 80.0);

  // Weaker as it comes on and as it leaves the screen.
  float entry = mix(0.2, 1.0, 4.0 * uProgress * (1.0 - uProgress));
  float bodyA = intensity * uAlpha * entry;
  float high = band * uAlpha * entry * uSwell;
  vec3 emit = (col * fresnel * 0.55 + vec3(spec) * 1.1) * high;
  gl_FragColor = dusked(vec4(col * bodyA + emit, min(bodyA + (fresnel * 0.4 + spec * 0.9) * high, 1.0)) * clear);
}`;xo=393*852,vo=9e6,yo={anticipation:0,pull:0,inhale:0,gatherGlow:0,gatherDots:0};Mo=t=>{let[e,n,o]=fr(t);return[e*255,n*255,o*255]},Vn=(t,e,n)=>[t[0]+(e[0]-t[0])*n,t[1]+(e[1]-t[1])*n,t[2]+(e[2]-t[2])*n];Et=t=>t*t*(3-2*t),hr=t=>1-(1-t)**3,fr=t=>{let e=t.replace("#",""),n=parseInt(e.length===3?e.replace(/./g,"$&$&"):e,16)||0;return[(n>>16)/255,(n>>8&255)/255,(n&255)/255]},wn=t=>new Promise(e=>setTimeout(e,t));Ht=!1,ba=()=>typeof document<"u"&&!document.hidden&&typeof document.startViewTransition=="function"&&!matchMedia("(prefers-reduced-motion: reduce)").matches,wa=(t,e,n,o)=>Va(t,{span:e??Math.min(innerWidth,innerHeight),keep:n,above:o,skip:n&&(a=>a===n)});an=null});Un();Nn();ca();xa();var ko={look:"band",gather:620,hold:1,strike:1,snap:440,release:220,run:2700,tight:28,curve:.12,alpha:1.1,brightness:1.15,dim:1.15,swell:.15,tones:0,soft:1.2,dusk:.09},Co={dark:{a:[.6845,.4668,.5485],b:[.3523,.3275,.4449],c:[.5,.5,.5],d:[.8777,.2144,.525]},light:{a:[.2145,.5587,.8347],b:[.258,.2285,.173],c:[.5,.5,.5],d:[.3511,.9302,.6401]}},xr=()=>Promise.resolve().then(()=>(xa(),wr)),Lo=()=>{xr().catch(()=>{})};function Ao(t,e,n){if(!e||document.hidden||matchMedia("(prefers-reduced-motion: reduce)").matches){n();return}xr().then(({sweepFrom:o,sweepPage:a})=>{let{at:s,keep:h,above:u}=o(e,"center");a({at:s,keep:h,above:u,from:"top",colors:null,tune:{...ko,palette:Co[t]},work:Promise.resolve(),change:n})||n()},n)}var vr=1.08,Po=1.04,yr=.08,Fo=6,Bo=.25,va=.16,Mr=.15,Zn={x:24,y:20},Pn={amount:.5,in:30,out:5,even:4,back:12},Do=`
${Wa}
:where([data-glass-host]){position:relative;isolation:isolate}
[data-glass-host],[data-glass-anchor]{-webkit-tap-highlight-color:transparent}
[data-glass-host][data-glass-ready]{background:transparent!important;border-color:transparent!important;box-shadow:none!important;-webkit-backdrop-filter:none!important;backdrop-filter:none!important}
@keyframes glass-in{from{opacity:0;filter:blur(3px);transform:translateY(4px)}}
[data-glass-in]{animation:glass-in var(--glass-swap-time,.38s) var(--glass-swap-ease,cubic-bezier(.2,.8,.2,1)) both}
@keyframes glass-letter{from{opacity:0;filter:blur(10px) brightness(0)}}
[data-glass-letter]{animation:glass-letter var(--glass-letter-time,.4s) var(--glass-letter-ease,ease-out) both;animation-delay:calc(var(--glass-c,0) * .01s)}
@keyframes glass-draw{from{stroke-dashoffset:25}}
[data-glass-draw]{stroke-dasharray:25;animation:glass-draw .42s cubic-bezier(.65,0,.35,1) .12s both}
@keyframes glass-spin{to{transform:rotate(1turn)}}
[data-glass-spin]{animation:glass-spin .8s linear infinite}
[data-glass-ready] [data-glass-fallback]{visibility:hidden}
@keyframes glass-fade{from{opacity:0}}
@keyframes glass-breathe{50%{opacity:.35}}
@media (prefers-reduced-motion:reduce){[data-glass-draw]{animation:none}[data-glass-in],[data-glass-letter]{animation:glass-fade .15s ease-out both}[data-glass-spin]{animation:glass-breathe 1.6s ease-in-out infinite}}
`;function Sr(){if(document.getElementById("liquid-glass-css"))return;let t=document.createElement("style");t.id="liquid-glass-css",t.textContent=Do,document.head.appendChild(t)}function Go(t,e={}){let n=Wt();if(!n)return null;Sr();let a=(e.material??"tinted")==="clear",s=e.swell??!0,h=e.pull??!0,u=e.tint??.6,l=e.blur??0,c=e.droplet??"none",p=va,f=document.createElement("canvas");f.setAttribute("aria-hidden","true"),Object.assign(f.style,{position:"absolute",zIndex:"-1",maxWidth:"none",pointerEvents:"none",width:"0px",height:"0px"}),t.insertBefore(f,t.firstChild);let M=f.getContext("2d");if(!M)return f.remove(),null;let S=0,R=0,L=!1,G=null,B=null,E=[1,1,1],y=[[1,1,1],[1,1,1]],T=null,m=1,F=!1,U=!1,O=!1,q=!1,ee=!1,ue={x:0,v:0},_={x:0,v:0},K={x:0,v:0},he={x:1,v:0},Z={x:c==="apart"?1:0,v:0},H=c==="apart"?0:1,ce=0,be=0,X=!1,re=0,me=0,ze="",I="",oe="",pe=Q=>{ze!==Q&&(ze=Q,Q?t.style.setProperty("--glass-bend",Q):t.style.removeProperty("--glass-bend"))},w=()=>{X=!1,q?(_.v+=Zn.x,K.v+=Zn.y):be=va},le=()=>1+2*Fo/Math.max(S,1),j={canvas:document.createElement("canvas"),ctx:null,key:"",at:0,stale:!0,fill:""},se={canvas:f,ctx:M,dirty:!0,visible:!1,button:s,pull:h&&s,grow:1,step:(Q,Ce)=>{if(Ce)return ue.x=_.x=K.x=ue.v=_.v=K.v=0,Z.x=L&&c==="apart"?1:0,Z.v=0,H=Z.x?0:1,me=q?1:0,ce=be=re=0,X=!1,pe(""),he.x=1,se.grow=1,m!==1&&(se.dirty=!0),m=1,!1;let Se=ce>0;ce=Math.max(0,ce-Q);let Ke=be>0;be=Math.max(0,be-Q);let Pe=q||Se||Ke?1:0,Oe=O||s&&se.held===!0||Se,Je=Oe?Math.min(vr,le()):Pe?Math.min(Po,le()):1,je=Pt(ue,Oe?1:0,Jt.press,Q),Me=Pt(_,Pe,Jt.hoverX,Q),Qe=Pt(K,Pe,Jt.hoverY,Q),Ne=Pt(he,Je,Jt.press,Q),Ie=c==="apart"&&se.visible&&!O,We=L?Pt(Z,Ie?1:0,Ie?Jt.dropletOut:Jt.dropletIn,Q):!1;H=D(H+(Ie?-1:1)*Q*12),X&&(Ie||Z.x<Mr)&&w(),re=D(re+((Se?1:0)-re)*Math.min(1,Q*(Se?Pn.in:Pn.out))),!Se&&re<.004&&(re=0),me=D(me+(Pe-me)*Math.min(1,Q*(Pe>me?Pn.even:Pn.back)));let Ge=re*Pn.amount*2*yr;pe(re?`${(1+Ge*(_.x-me)*R/Math.max(S,1)).toFixed(4)} ${(1+Ge*(K.x-me)).toFixed(4)}`:""),se.grow=he.x;let bt=1-m>.004;return m=bt?m+(1-m)*Math.min(1,Q*14):1,je||Me||Qe||Ne||We||Se||Ke||X||re>0||bt},lens:Q=>{if(Q){S=t.offsetWidth,R=t.offsetHeight;let Te=getComputedStyle(t),ct=Le=>Le.endsWith("%")?Math.min(S,R)*parseFloat(Le)/100:parseFloat(Le)||0,rt=ct(Te.borderTopLeftRadius);G=rt>=Math.min(S,R)/2-.5?null:rt;let dt=[rt,ct(Te.borderTopRightRadius),ct(Te.borderBottomRightRadius),ct(Te.borderBottomLeftRadius)];B=G!==null&&dt.some(Le=>Math.abs(Le-rt)>.01)?dt:null;let Lt=L;L=c!=="none"&&[...t.children].some(Le=>Le.hasAttribute("data-glass-drop")),L!==Lt&&n.wake();let vt=n.resolveColor(mn(t.parentElement));if(E=[vt[0],vt[1],vt[2]],a){let Le=.2126*E[0]+.7152*E[1]+.0722*E[2],Dt=Le>.5?[1,1,1]:[0,0,0];t.dataset.glassTone=Le>.5?"light":"dark",y=[Dt,Dt],T=null,m=1,U=!0}else{let Le="glassReady"in t.dataset,Dt=t.style.transition;t.style.transition="none",Le&&delete t.dataset.glassReady;let ht=getComputedStyle(t),wt=n.resolveColor(ht.backgroundColor),on=ht.borderTopStyle==="solid"&&parseFloat(ht.borderTopWidth)||0,At=n.resolveColor(ht.borderTopColor),sn=ht.backgroundImage!=="none"||ht.borderTopStyle!=="solid"&&ht.borderTopStyle!=="none";Le&&(t.dataset.glassReady="",getComputedStyle(t).backgroundColor),t.style.transition=Dt;let Gt=Qt(E,[wt[0],wt[1],wt[2]],wt[3]),Yt=on>0&&At[3]>.02?Qt(Gt,[At[0],At[1],At[2]],At[3]):null;F=sn||wt[3]<.02&&!Yt;let Fe=U?Qt(y[0],y[1],m):Gt,ln=U&&T?Qt(T[0],T[1],m):Yt??Gt,xn=U&&(Fe.some((vn,Fn)=>Math.abs(vn-Gt[Fn])>.004)||!!T!=!!Yt);y=[Fe,Gt],T=Yt?[ln,Yt]:null,m=xn?0:1,U=!0,xn&&n.wake()}}if(S<2||R<2)return null;if(F)return ee&&(ee=!1,delete t.dataset.glassReady),null;let Ce=D(ue.x,-.12,1.15),Se=Math.max(.5,he.x),Ke=gt(1,Math.min(vr,le()),Ce)/Se,Pe=R*yr/Se,Oe=L?D(Z.x,0,1.06):0,Je=R*(1+Bo)*Oe,je=Math.max(1,R),Me=R/2*Ke+Pe*K.x,Qe=(S/2-R/2)*Ke+Pe*gt(_.x-K.x,_.x*.5,Vt(0,.15,Oe)),Ne=Math.max(S/2*Ke+Pe*_.x,Oe>.001?Qe+Me:0),Ie=se.pulled?.sx??1,We=se.pulled?.sy??1,Ge=Ie===1&&We===1?0:Math.max(S,R)<=ke.smallUntil?ke.smallStretchMax:ke.stretchMax,bt=s?Math.ceil(ia(R)/4)+3:0,kt=Te=>Math.max(8,Math.ceil(Ne*(1+Te)-S/2+2),bt),Ct=Te=>Math.max(10,Math.ceil(Me*(1+Te)-R/2+2),bt),Ze=kt(Ge),C=Ct(Ge),J=((s?22:11)*1.6+(s?34:20.4)*1.5)/Cn,Y=Math.round(je*Math.max(.8,J+.08)+4),de=Ge?{x:Ze-kt(0),top:C-Ct(0)}:void 0,Ee=`${Ze+S/2}px ${C+R/2}px`,we=Ie===1&&We===1?"":`${(1/Ie).toFixed(6)} ${(1/We).toFixed(6)}`;(we!==I||we&&Ee!==oe)&&(f.style.transformOrigin=oe=Ee,f.style.scale=I=we);let ne=t.getBoundingClientRect(),$=D(ue.x),ae=je/Cn,Re=gt(Cn*.42,62,$),et=G===null?999:G*(Me/(R/2)),_t=B?B.map(Te=>Te*(Me/(R/2))):void 0,Bt=R*.34*We*Vt(0,.15,Oe)*(1-Vt(.8,1,Oe)),rn=Math.hypot(Me*We,Je*Ke*Ie/2)-Me*We;return{left:-Ze-t.clientLeft,top:-C-t.clientTop,width:S+2*Ze,height:R+C+Y,room:de,unit:ae,cx:Ze+S/2,cy:C+R/2,hx:((S/2-Je/2)*Ke+Pe*_.x)*Ie,hy:Me*We,radius:et,corners:_t,bodyX:-Je/2*Ke*Ie,droplet:Oe>.001?{x:Qe*Ie,r:Me*We,k:gt(Bt,Math.min(Bt,4*rn),H)}:void 0,bevel:G===null?Re:Math.min(Re,et/ae*1.2),band:G===null||L?void 0:Re*.35,shadow:.12*gt(.55,1,$),shadowSoftness:34*gt(.6,1,$),shadowOffset:22*gt(.5,1,$),strength:1,color:Qt(y[0],y[1],m),border:T?Qt(T[0],T[1],m):void 0,surface:E,edgeClear:.2,cursorLight:!0,pointerLight:!0,reflection:a?{height:je,live:!1,paint:(Te,ct)=>{let rt=t.getBoundingClientRect(),dt={left:rt.left+(rt.width-S)/2-Ze,top:rt.top+(rt.height-R)/2-C,width:S+2*Ze,height:R+C+Y};Ia(Te,document.body,dt,ct,{skip:Lt=>Lt===t||Lt.hasAttribute("data-glass-skip"),onStale:ie})}}:void 0,refraction:a?{paint:Te=>{Te.translate(Ze,C);let ct=Ha(E),rt=ct!==j.fill;j.fill=ct,Te.fillStyle=ct,Te.fillRect(-Ze,-C,S+2*Ze,R+C+Y);let dt=t.getBoundingClientRect(),Lt=dt.left+(dt.width-S)/2,vt=dt.top+(dt.height-R)/2,Le=Te.canvas,Dt=`${Le.width}:${Le.height}:${Math.round(Lt*2)}:${Math.round(vt*2)}`,ht=performance.now();j.ctx||(j.ctx=j.canvas.getContext("2d"));let wt=!!j.ctx&&(j.stale||rt||Dt!==j.key||ht-j.at>150);if(j.ctx&&wt){j.stale=!1,j.key=Dt,j.at=ht,(j.canvas.width!==Le.width||j.canvas.height!==Le.height)&&(j.canvas.width=Le.width,j.canvas.height=Le.height);let on=Te.getTransform();j.ctx.setTransform(1,0,0,1,0,0),j.ctx.clearRect(0,0,j.canvas.width,j.canvas.height),j.ctx.setTransform(on),Zt(j.ctx,document.body,{origin:{left:Lt,top:vt},region:{left:Lt-Ze,top:vt-C,right:Lt+S+Ze,bottom:vt+R+Y},skip:At=>At===t||At.hasAttribute("data-glass-skip"),onStale:()=>{j.stale=!0,ie()}})}return Te.save(),Te.setTransform(1,0,0,1,0,0),Te.drawImage(j.canvas,0,0),Te.restore(),wt},refract:gt(44,37,$),magnify:0,dispersion:.12,blurCenter:.35,blurEdge:2.2,frost:D(u),blur:l}:void 0,screenX:ne.left+ne.width/2,screenY:ne.top+ne.height/2,scale:ne.width/Math.max(S*Ie,.001)}},drawn:()=>{ee||(ee=!0,t.dataset.glassReady="")},lost:()=>{delete t.dataset.glassReady,se.grow=1}},_e=()=>t.matches(":disabled, [aria-disabled='true']"),ie=()=>{se.dirty=!0,n.wake()},Ve=()=>{!s||_e()||(O=!0,n.wake())},Ye=()=>{O=!1,n.wake()},at=Q=>{!s||Q.pointerType!=="mouse"||_e()||(q=!0,ie())},Rt=()=>{O=!1,q=!1,ie()};t.addEventListener("pointerdown",Ve),t.addEventListener("pointerup",Ye),t.addEventListener("pointercancel",Ye),t.addEventListener("pointerenter",at),t.addEventListener("pointerleave",Rt),t.addEventListener("glass-measure",ie);let mt=new IntersectionObserver(([Q])=>{se.visible=Q.isIntersecting,ie()});mt.observe(t);let Ft=new ResizeObserver(ie);Ft.observe(t);let fe=new MutationObserver(ie);fe.observe(t,{childList:!0,attributes:!0,attributeFilter:["class","disabled","aria-disabled","data-state"]});let ye=new MutationObserver(ie);return ye.observe(document.documentElement,{attributes:!0,attributeFilter:["data-theme","class"]}),n.add(se),{setDroplet(Q){let Ce=c;c=Q,Ce!==Q&&Ce!=="none"&&Q!=="none"&&s&&(L&&Q==="merged"&&Z.x>=Mr?X=!0:w()),ie()},pulse(Q){s&&(q&&(_.v+=Zn.x,K.v+=Zn.y),p=Q??va,ce=Math.max(0,p),n.light(se),ie())},dirty:ie,destroy(){n.remove(se),M.clearRect(0,0,f.width,f.height),f.remove(),mt.disconnect(),Ft.disconnect(),fe.disconnect(),ye.disconnect(),t.removeEventListener("pointerdown",Ve),t.removeEventListener("pointerup",Ye),t.removeEventListener("pointercancel",Ye),t.removeEventListener("pointerenter",at),t.removeEventListener("pointerleave",Rt),t.removeEventListener("glass-measure",ie),delete t.dataset.glassReady,delete t.dataset.glassTone,t.style.removeProperty("--glass-bend")}}}var zo={download:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4.5v11.5"/><path d="m7.2 11.4 4.8 4.8 4.8-4.8"/><path d="M5.5 19.5h13"/></svg>',arrow:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 12h14"/><path d="m11 5 7 7-7 7"/></svg>',spinner:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" aria-hidden="true" data-glass-spin=""><path d="M21 12a9 9 0 1 1-6.22-8.56"/></svg>',check:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path data-glass-draw="" d="M4.5 12.75l6 6 9-13.5"/></svg>'};function os(t,e){Sr();let n="idle",o=e.idleText,a=e.icon??"download",s=e.unified??!1,h=0,u=0,l=!1;t.dataset.glassHost="",t.dataset.glassTempo="quick",t.dataset.state="idle",t.classList.add("gab"),s&&t.classList.add("gab-u"),t.innerHTML='<span class="gab-clip" aria-hidden="true"><span class="gab-sizer"></span><span class="gab-txt"></span></span>'+(s?"":'<span class="gab-gap" aria-hidden="true"></span><span class="gab-div" data-glass-fallback="" aria-hidden="true"></span>')+`<span class="gab-drop"${s?"":' data-glass-drop=""'} aria-hidden="true"><span class="gab-ic"></span></span><span class="gab-sr"></span><span class="gab-sr" role="status" aria-live="polite"></span>`;let c=t.querySelector(".gab-clip"),p=t.querySelector(".gab-sizer"),f=t.querySelector(".gab-txt"),M=t.querySelector(".gab-drop"),S=t.querySelector(".gab-ic"),R=t.querySelectorAll(".gab-sr")[0],L=t.querySelectorAll(".gab-sr")[1],G=Go(t,{material:e.material??"tinted",droplet:s?"none":"apart",swell:!0,pull:!0}),B=()=>{let F=p.offsetWidth;F>0&&(c.style.width=`${F}px`)},E=new ResizeObserver(B);E.observe(p);let y=(F,U)=>{if(p.textContent=F,B(),f.textContent="",!U){f.textContent=F;return}let O=document.createDocumentFragment();Array.from(F).forEach((q,ee)=>{let ue=document.createElement("span");ue.setAttribute("data-glass-letter",""),ue.style.setProperty("--glass-c",String(ee)),ue.textContent=q,O.appendChild(ue)}),f.appendChild(O)},T=(F,U)=>{S.innerHTML=zo[F],U?(S.removeAttribute("data-glass-in"),S.offsetWidth,S.setAttribute("data-glass-in","")):S.removeAttribute("data-glass-in")},m=(F,U,O)=>{n=F,t.dataset.state=F,F==="pending"?t.setAttribute("aria-busy","true"):t.removeAttribute("aria-busy"),y(U,O),T(F==="idle"?a:F==="pending"?"spinner":"check",O),s||G?.setDroplet(F==="idle"?"apart":"merged"),F==="idle"?(R.textContent=U,L.textContent=""):L.textContent=U,G?.dirty();let q=performance.now(),ee=()=>{G?.dirty(),performance.now()-q<380&&requestAnimationFrame(ee)};requestAnimationFrame(ee)};return y(o,!1),T(a,!1),R.textContent=o,{setIdle(F,U){o=F,U&&(a=U),n==="idle"&&(y(o,!1),T(a,!1),R.textContent=o,G?.dirty())},trigger({pendingLabel:F,successLabel:U,pendingMs:O=520,resetAfter:q=3600,onSuccess:ee}){return n!=="idle"?!1:(clearTimeout(h),clearTimeout(u),l=!0,m("pending",F,!0),h=window.setTimeout(()=>{m("success",U,!0);let ue=.25+.01*Math.max(0,Array.from(U).length-1);G?.pulse(Math.max(ue,.54)+.55),ee?.(),q>0&&(u=window.setTimeout(()=>{n==="success"&&m("idle",o,l)},q))},O),!0)},reset(){clearTimeout(h),clearTimeout(u),n!=="idle"&&m("idle",o,l)},isBusy(){return n!=="idle"},destroy(){clearTimeout(h),clearTimeout(u),E.disconnect(),G?.destroy(),t.classList.remove("gab"),delete t.dataset.glassHost,delete t.dataset.glassTempo,delete t.dataset.state}}}export{Do as GLASS_CSS,jr as gatherPage,os as mountGlassActionButton,Go as mountGlassLayer,jn as sweepFrom,gr as sweepPage,Ao as turnGlassTheme,Lo as warmThemeSweep};
