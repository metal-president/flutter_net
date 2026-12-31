(function dartProgram(){function copyProperties(a,b){var s=Object.keys(a)
for(var r=0;r<s.length;r++){var q=s[r]
b[q]=a[q]}}function mixinPropertiesHard(a,b){var s=Object.keys(a)
for(var r=0;r<s.length;r++){var q=s[r]
if(!b.hasOwnProperty(q)){b[q]=a[q]}}}function mixinPropertiesEasy(a,b){Object.assign(b,a)}var z=function(){var s=function(){}
s.prototype={p:{}}
var r=new s()
if(!(Object.getPrototypeOf(r)&&Object.getPrototypeOf(r).p===s.prototype.p))return false
try{if(typeof navigator!="undefined"&&typeof navigator.userAgent=="string"&&navigator.userAgent.indexOf("Chrome/")>=0)return true
if(typeof version=="function"&&version.length==0){var q=version()
if(/^\d+\.\d+\.\d+\.\d+$/.test(q))return true}}catch(p){}return false}()
function inherit(a,b){a.prototype.constructor=a
a.prototype["$i"+a.name]=a
if(b!=null){if(z){Object.setPrototypeOf(a.prototype,b.prototype)
return}var s=Object.create(b.prototype)
copyProperties(a.prototype,s)
a.prototype=s}}function inheritMany(a,b){for(var s=0;s<b.length;s++){inherit(b[s],a)}}function mixinEasy(a,b){mixinPropertiesEasy(b.prototype,a.prototype)
a.prototype.constructor=a}function mixinHard(a,b){mixinPropertiesHard(b.prototype,a.prototype)
a.prototype.constructor=a}function lazy(a,b,c,d){var s=a
a[b]=s
a[c]=function(){if(a[b]===s){a[b]=d()}a[c]=function(){return this[b]}
return a[b]}}function lazyFinal(a,b,c,d){var s=a
a[b]=s
a[c]=function(){if(a[b]===s){var r=d()
if(a[b]!==s){A.q1(b)}a[b]=r}var q=a[b]
a[c]=function(){return q}
return q}}function makeConstList(a,b){if(b!=null)A.h(a,b)
a.$flags=7
return a}function convertToFastObject(a){function t(){}t.prototype=a
new t()
return a}function convertAllToFastObject(a){for(var s=0;s<a.length;++s){convertToFastObject(a[s])}}var y=0
function instanceTearOffGetter(a,b){var s=null
return a?function(c){if(s===null)s=A.jZ(b)
return new s(c,this)}:function(){if(s===null)s=A.jZ(b)
return new s(this,null)}}function staticTearOffGetter(a){var s=null
return function(){if(s===null)s=A.jZ(a).prototype
return s}}var x=0
function tearOffParameters(a,b,c,d,e,f,g,h,i,j){if(typeof h=="number"){h+=x}return{co:a,iS:b,iI:c,rC:d,dV:e,cs:f,fs:g,fT:h,aI:i||0,nDA:j}}function installStaticTearOff(a,b,c,d,e,f,g,h){var s=tearOffParameters(a,true,false,c,d,e,f,g,h,false)
var r=staticTearOffGetter(s)
a[b]=r}function installInstanceTearOff(a,b,c,d,e,f,g,h,i,j){c=!!c
var s=tearOffParameters(a,false,c,d,e,f,g,h,i,!!j)
var r=instanceTearOffGetter(c,s)
a[b]=r}function setOrUpdateInterceptorsByTag(a){var s=v.interceptorsByTag
if(!s){v.interceptorsByTag=a
return}copyProperties(a,s)}function setOrUpdateLeafTags(a){var s=v.leafTags
if(!s){v.leafTags=a
return}copyProperties(a,s)}function updateTypes(a){var s=v.types
var r=s.length
s.push.apply(s,a)
return r}function updateHolder(a,b){copyProperties(b,a)
return a}var hunkHelpers=function(){var s=function(a,b,c,d,e){return function(f,g,h,i){return installInstanceTearOff(f,g,a,b,c,d,[h],i,e,false)}},r=function(a,b,c,d){return function(e,f,g,h){return installStaticTearOff(e,f,a,b,c,[g],h,d)}}
return{inherit:inherit,inheritMany:inheritMany,mixin:mixinEasy,mixinHard:mixinHard,installStaticTearOff:installStaticTearOff,installInstanceTearOff:installInstanceTearOff,_instance_0u:s(0,0,null,["$0"],0),_instance_1u:s(0,1,null,["$1"],0),_instance_2u:s(0,2,null,["$2"],0),_instance_0i:s(1,0,null,["$0"],0),_instance_1i:s(1,1,null,["$1"],0),_instance_2i:s(1,2,null,["$2"],0),_static_0:r(0,null,["$0"],0),_static_1:r(1,null,["$1"],0),_static_2:r(2,null,["$2"],0),makeConstList:makeConstList,lazy:lazy,lazyFinal:lazyFinal,updateHolder:updateHolder,convertToFastObject:convertToFastObject,updateTypes:updateTypes,setOrUpdateInterceptorsByTag:setOrUpdateInterceptorsByTag,setOrUpdateLeafTags:setOrUpdateLeafTags}}()
function initializeDeferredHunk(a){x=v.types.length
a(hunkHelpers,v,w,$)}var J={
k3(a,b,c,d){return{i:a,p:b,e:c,x:d}},
jd(a){var s,r,q,p,o,n="_$dart_js",m=a[v.dispatchPropertyName]
if(m==null)if($.k1==null){A.pl()
m=a[v.dispatchPropertyName]}if(m!=null){s=m.p
if(!1===s)return m.i
if(!0===s)return a
r=Object.getPrototypeOf(a)
if(s===r)return m.i
if(m.e===r)throw A.f(A.jO("Return interceptor for "+A.i(s(a,m))))}q=a.constructor
if(q==null)p=null
else{o=$.iB
if(o==null)o=$.iB=A.jc(n)
p=q[o]}if(p!=null)return p
p=A.ps(a)
if(p!=null)return p
if(typeof a=="function")return B.ds
s=Object.getPrototypeOf(a)
if(s==null)return B.ar
if(s===Object.prototype)return B.ar
if(typeof q=="function"){o=$.iB
if(o==null)o=$.iB=A.jc(n)
Object.defineProperty(q,o,{value:B.a2,enumerable:false,writable:true,configurable:true})
return B.a2}return B.a2},
kn(a,b){if(a<0||a>4294967295)throw A.f(A.a8(a,0,4294967295,"length",null))
return J.mT(new Array(a),b)},
ko(a,b){if(a<0)throw A.f(A.eS("Length must be a non-negative integer: "+a))
return A.h(new Array(a),b.h("w<0>"))},
mT(a,b){var s=A.h(a,b.h("w<0>"))
s.$flags=1
return s},
mU(a,b){var s=t.bP
return J.mv(s.a(a),s.a(b))},
kp(a){if(a<256)switch(a){case 9:case 10:case 11:case 12:case 13:case 32:case 133:case 160:return!0
default:return!1}switch(a){case 5760:case 8192:case 8193:case 8194:case 8195:case 8196:case 8197:case 8198:case 8199:case 8200:case 8201:case 8202:case 8232:case 8233:case 8239:case 8287:case 12288:case 65279:return!0
default:return!1}},
mV(a,b){var s,r
for(s=a.length;b<s;){r=a.charCodeAt(b)
if(r!==32&&r!==13&&!J.kp(r))break;++b}return b},
mW(a,b){var s,r,q
for(s=a.length;b>0;b=r){r=b-1
if(!(r<s))return A.b(a,r)
q=a.charCodeAt(r)
if(q!==32&&q!==13&&!J.kp(q))break}return b},
cw(a){if(typeof a=="number"){if(Math.floor(a)==a)return J.du.prototype
return J.fc.prototype}if(typeof a=="string")return J.bV.prototype
if(a==null)return J.dv.prototype
if(typeof a=="boolean")return J.fb.prototype
if(Array.isArray(a))return J.w.prototype
if(typeof a!="object"){if(typeof a=="function")return J.bw.prototype
if(typeof a=="symbol")return J.cL.prototype
if(typeof a=="bigint")return J.cK.prototype
return a}if(a instanceof A.F)return a
return J.jd(a)},
bb(a){if(typeof a=="string")return J.bV.prototype
if(a==null)return a
if(Array.isArray(a))return J.w.prototype
if(typeof a!="object"){if(typeof a=="function")return J.bw.prototype
if(typeof a=="symbol")return J.cL.prototype
if(typeof a=="bigint")return J.cK.prototype
return a}if(a instanceof A.F)return a
return J.jd(a)},
da(a){if(a==null)return a
if(Array.isArray(a))return J.w.prototype
if(typeof a!="object"){if(typeof a=="function")return J.bw.prototype
if(typeof a=="symbol")return J.cL.prototype
if(typeof a=="bigint")return J.cK.prototype
return a}if(a instanceof A.F)return a
return J.jd(a)},
ph(a){if(typeof a=="number")return J.cJ.prototype
if(typeof a=="string")return J.bV.prototype
if(a==null)return a
if(!(a instanceof A.F))return J.cl.prototype
return a},
jb(a){if(typeof a=="string")return J.bV.prototype
if(a==null)return a
if(!(a instanceof A.F))return J.cl.prototype
return a},
hp(a){if(a==null)return a
if(typeof a!="object"){if(typeof a=="function")return J.bw.prototype
if(typeof a=="symbol")return J.cL.prototype
if(typeof a=="bigint")return J.cK.prototype
return a}if(a instanceof A.F)return a
return J.jd(a)},
a4(a,b){if(a==null)return b==null
if(typeof a!="object")return b!=null&&a===b
return J.cw(a).n(a,b)},
ms(a,b){if(typeof b==="number")if(Array.isArray(a)||typeof a=="string"||A.pq(a,a[v.dispatchPropertyName]))if(b>>>0===b&&b<a.length)return a[b]
return J.bb(a).j(a,b)},
mt(a,b,c){return J.da(a).C(a,b,c)},
k9(a,b,c){return J.hp(a).eh(a,b,c)},
bN(a,b){return J.da(a).i(a,b)},
ju(a,b){return J.jb(a).bd(a,b)},
de(a){return J.hp(a).cW(a)},
mu(a,b,c){return J.hp(a).bg(a,b,c)},
ka(a){return J.hp(a).cX(a)},
bd(a,b,c){return J.hp(a).aO(a,b,c)},
mv(a,b){return J.ph(a).aZ(a,b)},
ht(a,b){return J.da(a).R(a,b)},
mw(a,b){return J.da(a).a0(a,b)},
p(a){return J.cw(a).gu(a)},
aj(a){return J.da(a).gE(a)},
aC(a){return J.bb(a).gq(a)},
mx(a){return J.da(a).gdj(a)},
kb(a){return J.cw(a).gN(a)},
my(a,b,c){return J.jb(a).bV(a,b,c)},
mz(a,b){return J.bb(a).sq(a,b)},
hu(a,b){return J.da(a).a2(a,b)},
mA(a,b){return J.jb(a).a3(a,b)},
mB(a,b,c){return J.jb(a).G(a,b,c)},
bO(a){return J.cw(a).k(a)},
f9:function f9(){},
fb:function fb(){},
dv:function dv(){},
dw:function dw(){},
bW:function bW(){},
fs:function fs(){},
cl:function cl(){},
bw:function bw(){},
cK:function cK(){},
cL:function cL(){},
w:function w(a){this.$ti=a},
fa:function fa(){},
hG:function hG(a){this.$ti=a},
dg:function dg(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
cJ:function cJ(){},
du:function du(){},
fc:function fc(){},
bV:function bV(){}},A={jA:function jA(){},
mE(a,b,c){if(t.X.b(a))return new A.ev(a,b.h("@<0>").l(c).h("ev<1,2>"))
return new A.c3(a,b.h("@<0>").l(c).h("c3<1,2>"))},
kq(a){return new A.dy("Field '"+a+"' has been assigned during initialization.")},
mY(a){return new A.dy("Field '"+a+"' has not been initialized.")},
r(a,b){a=a+b&536870911
a=a+((a&524287)<<10)&536870911
return a^a>>>6},
bm(a){a=a+((a&67108863)<<3)&536870911
a^=a>>>11
return a+((a&16383)<<15)&536870911},
d9(a,b,c){return a},
k2(a){var s,r
for(s=$.aI.length,r=0;r<s;++r)if(a===$.aI[r])return!0
return!1},
bk(a,b,c,d){A.an(b,"start")
if(c!=null){A.an(c,"end")
if(b>c)A.Q(A.a8(b,0,c,"start",null))}return new A.j(a,b,c,d.h("j<0>"))},
kt(a,b,c,d){if(t.X.b(a))return new A.dq(a,b,c.h("@<0>").l(d).h("dq<1,2>"))
return new A.cb(a,b,c.h("@<0>").l(d).h("cb<1,2>"))},
kC(a,b,c){var s="count"
if(t.X.b(a)){A.df(b,s,t.S)
A.an(b,s)
return new A.cI(a,b,c.h("cI<0>"))}A.df(b,s,t.S)
A.an(b,s)
return new A.bD(a,b,c.h("bD<0>"))},
mO(a,b,c){return new A.cH(a,b,c.h("cH<0>"))},
b_(){return new A.cg("No element")},
km(){return new A.cg("Too many elements")},
mR(){return new A.cg("Too few elements")},
c_:function c_(){},
dh:function dh(a,b){this.a=a
this.$ti=b},
c3:function c3(a,b){this.a=a
this.$ti=b},
ev:function ev(a,b){this.a=a
this.$ti=b},
es:function es(){},
di:function di(a,b){this.a=a
this.$ti=b},
dy:function dy(a){this.a=a},
aL:function aL(a){this.a=a},
hX:function hX(){},
t:function t(){},
X:function X(){},
j:function j(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.$ti=d},
aE:function aE(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
cb:function cb(a,b,c){this.a=a
this.b=b
this.$ti=c},
dq:function dq(a,b,c){this.a=a
this.b=b
this.$ti=c},
dE:function dE(a,b,c){var _=this
_.a=null
_.b=a
_.c=b
_.$ti=c},
b1:function b1(a,b,c){this.a=a
this.b=b
this.$ti=c},
bF:function bF(a,b,c){this.a=a
this.b=b
this.$ti=c},
cm:function cm(a,b,c){this.a=a
this.b=b
this.$ti=c},
bD:function bD(a,b,c){this.a=a
this.b=b
this.$ti=c},
cI:function cI(a,b,c){this.a=a
this.b=b
this.$ti=c},
e9:function e9(a,b,c){this.a=a
this.b=b
this.$ti=c},
dr:function dr(a){this.$ti=a},
ds:function ds(a){this.$ti=a},
c6:function c6(a,b,c){this.a=a
this.b=b
this.$ti=c},
cH:function cH(a,b,c){this.a=a
this.b=b
this.$ti=c},
c7:function c7(a,b,c){var _=this
_.a=a
_.b=b
_.c=-1
_.$ti=c},
O:function O(){},
bY:function bY(){},
cY:function cY(){},
aG:function aG(a,b){this.a=a
this.$ti=b},
i2:function i2(){},
eP:function eP(){},
lQ(a){var s=A.lP(a)
if(s!=null)return s
return"minified:"+a},
pq(a,b){var s
if(b!=null){s=b.x
if(s!=null)return s}return t.dX.b(a)},
i(a){var s
if(typeof a=="string")return a
if(typeof a=="number"){if(a!==0)return""+a}else if(!0===a)return"true"
else if(!1===a)return"false"
else if(a==null)return"null"
s=J.bO(a)
return s},
cR(a){var s,r=$.kw
if(r==null)r=$.kw=Symbol("identityHashCode")
s=a[r]
if(s==null){s=Math.random()*0x3fffffff|0
a[r]=s}return s},
kx(a,b){var s,r,q,p,o,n=null,m=/^\s*[+-]?((0x[a-f0-9]+)|(\d+)|([a-z0-9]+))\s*$/i.exec(a)
if(m==null)return n
if(3>=m.length)return A.b(m,3)
s=m[3]
if(b<2||b>36)throw A.f(A.a8(b,2,36,"radix",n))
if(b===10&&s!=null)return parseInt(a,10)
if(b<10||s==null){r=b<=10?47+b:86+b
q=m[1]
for(p=q.length,o=0;o<p;++o)if((q.charCodeAt(o)|32)>r)return n}return parseInt(a,b)},
dW(a){var s,r
if(!/^\s*[+-]?(?:Infinity|NaN|(?:\.\d+|\d+(?:\.\d*)?)(?:[eE][+-]?\d+)?)\s*$/.test(a))return null
s=parseFloat(a)
if(isNaN(s)){r=B.c.K(a)
if(r==="NaN"||r==="+NaN"||r==="-NaN")return s
return null}return s},
ft(a){var s,r,q,p
if(a instanceof A.F)return A.as(A.o(a),null)
s=J.cw(a)
if(s===B.dr||s===B.dt||t.cx.b(a)){r=B.a4(a)
if(r!=="Object"&&r!=="")return r
q=a.constructor
if(typeof q=="function"){p=q.name
if(typeof p=="string"&&p!=="Object"&&p!=="")return p}}return A.as(A.o(a),null)},
ky(a){var s,r,q
if(a==null||typeof a=="number"||A.jX(a))return J.bO(a)
if(typeof a=="string")return JSON.stringify(a)
if(a instanceof A.bP)return a.k(0)
if(a instanceof A.Z)return a.cM(!0)
s=$.mj()
for(r=0;r<1;++r){q=s[r].hi(a)
if(q!=null)return q}return"Instance of '"+A.ft(a)+"'"},
n7(a,b,c){var s,r,q,p
if(c<=500&&b===0&&c===a.length)return String.fromCharCode.apply(null,a)
for(s=b,r="";s<c;s=q){q=s+500
p=q<c?q:c
r+=String.fromCharCode.apply(null,a.subarray(s,p))}return r},
bB(a){var s
if(0<=a){if(a<=65535)return String.fromCharCode(a)
if(a<=1114111){s=a-65536
return String.fromCharCode((B.e.Y(s,10)|55296)>>>0,s&1023|56320)}}throw A.f(A.a8(a,0,1114111,null,null))},
je(a){throw A.f(A.lk(a))},
b(a,b){if(a==null)J.aC(a)
throw A.f(A.j8(a,b))},
j8(a,b){var s,r="index"
if(!A.la(b))return new A.be(!0,b,r,null)
s=A.ba(J.aC(a))
if(b<0||b>=s)return A.f8(b,s,a,null,r)
return A.jH(b,r)},
pa(a,b,c){if(a>c)return A.a8(a,0,c,"start",null)
if(b!=null)if(b<a||b>c)return A.a8(b,a,c,"end",null)
return new A.be(!0,b,"end",null)},
lk(a){return new A.be(!0,a,null,null)},
f(a){return A.a3(a,new Error())},
a3(a,b){var s
if(a==null)a=new A.el()
b.dartException=a
s=A.q2
if("defineProperty" in Object){Object.defineProperty(b,"message",{get:s})
b.name=""}else b.toString=s
return b},
q2(){return J.bO(this.dartException)},
Q(a,b){throw A.a3(a,b==null?new Error():b)},
V(a,b,c){var s
if(b==null)b=0
if(c==null)c=0
s=Error()
A.Q(A.oc(a,b,c),s)},
oc(a,b,c){var s,r,q,p,o,n,m,l,k
if(typeof b=="string")s=b
else{r="[]=;add;removeWhere;retainWhere;removeRange;setRange;setInt8;setInt16;setInt32;setUint8;setUint16;setUint32;setFloat32;setFloat64".split(";")
q=r.length
p=b
if(p>q){c=p/q|0
p%=q}s=r[p]}o=typeof c=="string"?c:"modify;remove from;add to".split(";")[c]
n=t.gs.b(a)?"list":"ByteData"
m=a.$flags|0
l="a "
if((m&4)!==0)k="constant "
else if((m&2)!==0){k="unmodifiable "
l="an "}else k=(m&1)!==0?"fixed-length ":""
return new A.en("'"+s+"': Cannot "+o+" "+l+k+n)},
z(a){throw A.f(A.ak(a))},
bE(a){var s,r,q,p,o,n
a=A.lK(a.replace(String({}),"$receiver$"))
s=a.match(/\\\$[a-zA-Z]+\\\$/g)
if(s==null)s=A.h([],t.s)
r=s.indexOf("\\$arguments\\$")
q=s.indexOf("\\$argumentsExpr\\$")
p=s.indexOf("\\$expr\\$")
o=s.indexOf("\\$method\\$")
n=s.indexOf("\\$receiver\\$")
return new A.i3(a.replace(new RegExp("\\\\\\$arguments\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$argumentsExpr\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$expr\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$method\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$receiver\\\\\\$","g"),"((?:x|[^x])*)"),r,q,p,o,n)},
i4(a){return function($expr$){var $argumentsExpr$="$arguments$"
try{$expr$.$method$($argumentsExpr$)}catch(s){return s.message}}(a)},
kH(a){return function($expr$){try{$expr$.$method$}catch(s){return s.message}}(a)},
jB(a,b){var s=b==null,r=s?null:b.method
return new A.fd(a,r,s?null:b.receiver)},
js(a){if(a==null)return new A.hM(a)
if(typeof a!=="object")return a
if("dartException" in a)return A.cy(a,a.dartException)
return A.oZ(a)},
cy(a,b){if(t.fz.b(b))if(b.$thrownJsError==null)b.$thrownJsError=a
return b},
oZ(a){var s,r,q,p,o,n,m,l,k,j,i,h,g
if(!("message" in a))return a
s=a.message
if("number" in a&&typeof a.number=="number"){r=a.number
q=r&65535
if((B.e.Y(r,16)&8191)===10)switch(q){case 438:return A.cy(a,A.jB(A.i(s)+" (Error "+q+")",null))
case 445:case 5007:A.i(s)
return A.cy(a,new A.dP())}}if(a instanceof TypeError){p=$.lU()
o=$.lV()
n=$.lW()
m=$.lX()
l=$.m_()
k=$.m0()
j=$.lZ()
$.lY()
i=$.m2()
h=$.m1()
g=p.ad(s)
if(g!=null)return A.cy(a,A.jB(A.q(s),g))
else{g=o.ad(s)
if(g!=null){g.method="call"
return A.cy(a,A.jB(A.q(s),g))}else if(n.ad(s)!=null||m.ad(s)!=null||l.ad(s)!=null||k.ad(s)!=null||j.ad(s)!=null||m.ad(s)!=null||i.ad(s)!=null||h.ad(s)!=null){A.q(s)
return A.cy(a,new A.dP())}}return A.cy(a,new A.fM(typeof s=="string"?s:""))}if(a instanceof RangeError){if(typeof s=="string"&&s.indexOf("call stack")!==-1)return new A.eb()
s=function(b){try{return String(b)}catch(f){}return null}(a)
return A.cy(a,new A.be(!1,null,null,typeof s=="string"?s.replace(/^RangeError:\s*/,""):s))}if(typeof InternalError=="function"&&a instanceof InternalError)if(typeof s=="string"&&s==="too much recursion")return new A.eb()
return a},
pi(a){var s
if(a==null)return new A.h8(a)
s=a.$cachedTrace
if(s!=null)return s
s=new A.h8(a)
if(typeof a==="object")a.$cachedTrace=s
return s},
jm(a){if(a==null)return J.p(a)
if(typeof a=="object")return A.cR(a)
return J.p(a)},
p1(a){if(typeof a=="number")return B.f.gu(a)
if(a instanceof A.hb)return A.cR(a)
if(a instanceof A.Z)return a.gu(a)
if(a instanceof A.i2)return a.gu(0)
return A.jm(a)},
lo(a,b){var s,r,q,p=a.length
for(s=0;s<p;s=q){r=s+1
q=r+1
b.C(0,a[s],a[r])}return b},
pg(a,b){var s,r=a.length
for(s=0;s<r;++s)b.i(0,a[s])
return b},
oq(a,b,c,d,e,f){t.b.a(a)
switch(A.ba(b)){case 0:return a.$0()
case 1:return a.$1(c)
case 2:return a.$2(c,d)
case 3:return a.$3(c,d,e)
case 4:return a.$4(c,d,e,f)}throw A.f(A.hC("Unsupported number of arguments for wrapped closure"))},
p2(a,b){var s=a.$identity
if(!!s)return s
s=A.p3(a,b)
a.$identity=s
return s},
p3(a,b){var s
switch(b){case 0:s=a.$0
break
case 1:s=a.$1
break
case 2:s=a.$2
break
case 3:s=a.$3
break
case 4:s=a.$4
break
default:s=null}if(s!=null)return s.bind(a)
return function(c,d,e){return function(f,g,h,i){return e(c,d,f,g,h,i)}}(a,b,A.oq)},
mJ(a2){var s,r,q,p,o,n,m,l,k,j,i=a2.co,h=a2.iS,g=a2.iI,f=a2.nDA,e=a2.aI,d=a2.fs,c=a2.cs,b=d[0],a=c[0],a0=i[b],a1=a2.fT
a1.toString
s=h?Object.create(new A.fD().constructor.prototype):Object.create(new A.cA(null,null).constructor.prototype)
s.$initialize=s.constructor
r=h?function static_tear_off(){this.$initialize()}:function tear_off(a3,a4){this.$initialize(a3,a4)}
s.constructor=r
r.prototype=s
s.$_name=b
s.$_target=a0
q=!h
if(q)p=A.kh(b,a0,g,f)
else{s.$static_name=b
p=a0}s.$S=A.mF(a1,h,g)
s[a]=p
for(o=p,n=1;n<d.length;++n){m=d[n]
if(typeof m=="string"){l=i[m]
k=m
m=l}else k=""
j=c[n]
if(j!=null){if(q)m=A.kh(k,m,g,f)
s[j]=m}if(n===e)o=m}s.$C=o
s.$R=a2.rC
s.$D=a2.dV
return r},
mF(a,b,c){if(typeof a=="number")return a
if(typeof a=="string"){if(b)throw A.f("Cannot compute signature for static tearoff.")
return function(d,e){return function(){return e(this,d)}}(a,A.mC)}throw A.f("Error in functionType of tearoff")},
mG(a,b,c,d){var s=A.kf
switch(b?-1:a){case 0:return function(e,f){return function(){return f(this)[e]()}}(c,s)
case 1:return function(e,f){return function(g){return f(this)[e](g)}}(c,s)
case 2:return function(e,f){return function(g,h){return f(this)[e](g,h)}}(c,s)
case 3:return function(e,f){return function(g,h,i){return f(this)[e](g,h,i)}}(c,s)
case 4:return function(e,f){return function(g,h,i,j){return f(this)[e](g,h,i,j)}}(c,s)
case 5:return function(e,f){return function(g,h,i,j,k){return f(this)[e](g,h,i,j,k)}}(c,s)
default:return function(e,f){return function(){return e.apply(f(this),arguments)}}(d,s)}},
kh(a,b,c,d){if(c)return A.mI(a,b,d)
return A.mG(b.length,d,a,b)},
mH(a,b,c,d){var s=A.kf,r=A.mD
switch(b?-1:a){case 0:throw A.f(new A.fB("Intercepted function with no arguments."))
case 1:return function(e,f,g){return function(){return f(this)[e](g(this))}}(c,r,s)
case 2:return function(e,f,g){return function(h){return f(this)[e](g(this),h)}}(c,r,s)
case 3:return function(e,f,g){return function(h,i){return f(this)[e](g(this),h,i)}}(c,r,s)
case 4:return function(e,f,g){return function(h,i,j){return f(this)[e](g(this),h,i,j)}}(c,r,s)
case 5:return function(e,f,g){return function(h,i,j,k){return f(this)[e](g(this),h,i,j,k)}}(c,r,s)
case 6:return function(e,f,g){return function(h,i,j,k,l){return f(this)[e](g(this),h,i,j,k,l)}}(c,r,s)
default:return function(e,f,g){return function(){var q=[g(this)]
Array.prototype.push.apply(q,arguments)
return e.apply(f(this),q)}}(d,r,s)}},
mI(a,b,c){var s,r
if($.kd==null)$.kd=A.kc("interceptor")
if($.ke==null)$.ke=A.kc("receiver")
s=b.length
r=A.mH(s,c,a,b)
return r},
jZ(a){return A.mJ(a)},
mC(a,b){return A.eO(v.typeUniverse,A.o(a.a),b)},
kf(a){return a.a},
mD(a){return a.b},
kc(a){var s,r,q,p=new A.cA("receiver","interceptor"),o=Object.getOwnPropertyNames(p)
o.$flags=1
s=o
for(o=s.length,r=0;r<o;++r){q=s[r]
if(p[q]===a)return q}throw A.f(A.eS("Field name "+a+" not found."))},
jc(a){return v.getIsolateTag(a)},
qR(a,b,c){Object.defineProperty(a,b,{value:c,enumerable:false,writable:true,configurable:true})},
ps(a){var s,r,q,p,o,n=A.q($.lp.$1(a)),m=$.j9[n]
if(m!=null){Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}s=$.ji[n]
if(s!=null)return s
r=v.interceptorsByTag[n]
if(r==null){q=A.jU($.lj.$2(a,n))
if(q!=null){m=$.j9[q]
if(m!=null){Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}s=$.ji[q]
if(s!=null)return s
r=v.interceptorsByTag[q]
n=q}}if(r==null)return null
s=r.prototype
p=n[0]
if(p==="!"){m=A.jl(s)
$.j9[n]=m
Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}if(p==="~"){$.ji[n]=s
return s}if(p==="-"){o=A.jl(s)
Object.defineProperty(Object.getPrototypeOf(a),v.dispatchPropertyName,{value:o,enumerable:false,writable:true,configurable:true})
return o.i}if(p==="+")return A.lF(a,s)
if(p==="*")throw A.f(A.jO(n))
if(v.leafTags[n]===true){o=A.jl(s)
Object.defineProperty(Object.getPrototypeOf(a),v.dispatchPropertyName,{value:o,enumerable:false,writable:true,configurable:true})
return o.i}else return A.lF(a,s)},
lF(a,b){var s=Object.getPrototypeOf(a)
Object.defineProperty(s,v.dispatchPropertyName,{value:J.k3(b,s,null,null),enumerable:false,writable:true,configurable:true})
return b},
jl(a){return J.k3(a,!1,null,!!a.$iaD)},
pu(a,b,c){var s=b.prototype
if(v.leafTags[a]===true)return A.jl(s)
else return J.k3(s,c,null,null)},
pl(){if(!0===$.k1)return
$.k1=!0
A.pm()},
pm(){var s,r,q,p,o,n,m,l
$.j9=Object.create(null)
$.ji=Object.create(null)
A.pk()
s=v.interceptorsByTag
r=Object.getOwnPropertyNames(s)
if(typeof window!="undefined"){window
q=function(){}
for(p=0;p<r.length;++p){o=r[p]
n=$.lJ.$1(o)
if(n!=null){m=A.pu(o,s[o],n)
if(m!=null){Object.defineProperty(n,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
q.prototype=n}}}}for(p=0;p<r.length;++p){o=r[p]
if(/^[A-Za-z_]/.test(o)){l=s[o]
s["!"+o]=l
s["~"+o]=l
s["-"+o]=l
s["+"+o]=l
s["*"+o]=l}}},
pk(){var s,r,q,p,o,n,m=B.aU()
m=A.d8(B.aV,A.d8(B.aW,A.d8(B.a5,A.d8(B.a5,A.d8(B.aX,A.d8(B.aY,A.d8(B.aZ(B.a4),m)))))))
if(typeof dartNativeDispatchHooksTransformer!="undefined"){s=dartNativeDispatchHooksTransformer
if(typeof s=="function")s=[s]
if(Array.isArray(s))for(r=0;r<s.length;++r){q=s[r]
if(typeof q=="function")m=q(m)||m}}p=m.getTag
o=m.getUnknownTag
n=m.prototypeForTag
$.lp=new A.jf(p)
$.lj=new A.jg(o)
$.lJ=new A.jh(n)},
d8(a,b){return a(b)||b},
nN(a,b){var s,r
for(s=0;s<a.length;++s){r=a[s]
if(!(s<b.length))return A.b(b,s)
if(!J.a4(r,b[s]))return!1}return!0},
p6(a,b){var s=b.length,r=v.rttc[""+s+";"+a]
if(r==null)return null
if(s===0)return r
if(s===r.length)return r.apply(null,b)
return r(b)},
jz(a,b,c,d,e,f){var s=b?"m":"",r=c?"":"i",q=d?"u":"",p=e?"s":"",o=function(g,h){try{return new RegExp(g,h)}catch(n){return n}}(a,s+r+q+p+f)
if(o instanceof RegExp)return o
throw A.f(A.aY("Illegal RegExp pattern ("+String(o)+")",a,null))},
pZ(a,b,c){var s
if(typeof b=="string")return a.indexOf(b,c)>=0
else if(b instanceof A.c8){s=B.c.X(a,c)
return b.b.test(s)}else return!J.ju(b,B.c.X(a,c)).gbR(0)},
ln(a){if(a.indexOf("$",0)>=0)return a.replace(/\$/g,"$$$$")
return a},
lK(a){if(/[[\]{}()*+?.\\^$|]/.test(a))return a.replace(/[[\]{}()*+?.\\^$|]/g,"\\$&")
return a},
dd(a,b,c){var s
if(typeof b=="string")return A.q0(a,b,c)
if(b instanceof A.c8){s=b.gcv()
s.lastIndex=0
return a.replace(s,A.ln(c))}return A.q_(a,b,c)},
q_(a,b,c){var s,r,q,p
for(s=J.ju(b,a),s=s.gE(s),r=0,q="";s.p();){p=s.gB()
q=q+a.substring(r,p.gbp())+c
r=p.gbi()}s=q+a.substring(r)
return s.charCodeAt(0)==0?s:s},
q0(a,b,c){var s,r,q
if(b===""){if(a==="")return c
s=a.length
for(r=c,q=0;q<s;++q)r=r+a[q]+c
return r.charCodeAt(0)==0?r:r}if(a.indexOf(b,0)<0)return a
if(a.length<500||c.indexOf("$",0)>=0)return a.split(b).join(c)
return a.replace(new RegExp(A.lK(b),"g"),A.ln(c))},
oF(a){var s=a.j(0,0)
s.toString
return s},
lh(a){return a},
k4(a,b,c,d){var s,r,q,p,o,n,m
if(c==null)c=A.oE()
for(s=b.bd(0,a),s=new A.er(s.a,s.b,s.c),r=t.lu,q=0,p="";s.p();){o=s.d
if(o==null)o=r.a(o)
n=o.b
m=n.index
p=p+A.i(A.lh(B.c.G(a,q,m)))+A.i(c.$1(o))
q=m+n[0].length}s=p+A.i(A.lh(B.c.X(a,q)))
return s.charCodeAt(0)==0?s:s},
lM(a,b,c,d){var s=a.indexOf(b,d)
if(s<0)return a
return A.lN(a,s,s+b.length,c)},
lN(a,b,c,d){return a.substring(0,b)+d+a.substring(c)},
a_:function a_(a,b){this.a=a
this.b=b},
cs:function cs(a,b){this.a=a
this.b=b},
eD:function eD(a,b){this.a=a
this.b=b},
ct:function ct(a,b){this.a=a
this.b=b},
d0:function d0(a,b){this.a=a
this.b=b},
d1:function d1(a,b){this.a=a
this.b=b},
d2:function d2(a,b){this.a=a
this.b=b},
d3:function d3(a,b,c){this.a=a
this.b=b
this.c=c},
eE:function eE(a,b,c){this.a=a
this.b=b
this.c=c},
eF:function eF(a){this.a=a},
eG:function eG(a){this.a=a},
eH:function eH(a){this.a=a},
eI:function eI(a){this.a=a},
eJ:function eJ(a){this.a=a},
cC:function cC(){},
ag:function ag(a,b,c){this.a=a
this.b=b
this.$ti=c},
ew:function ew(a,b){this.a=a
this.$ti=b},
co:function co(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
c5:function c5(a,b){this.a=a
this.$ti=b},
dm:function dm(){},
cD:function cD(a,b,c){this.a=a
this.b=b
this.$ti=c},
e1:function e1(){},
i3:function i3(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
dP:function dP(){},
fd:function fd(a,b,c){this.a=a
this.b=b
this.c=c},
fM:function fM(a){this.a=a},
hM:function hM(a){this.a=a},
h8:function h8(a){this.a=a
this.b=null},
bP:function bP(){},
eX:function eX(){},
eY:function eY(){},
fG:function fG(){},
fD:function fD(){},
cA:function cA(a,b){this.a=a
this.b=b},
fB:function fB(a){this.a=a},
b0:function b0(a){var _=this
_.a=0
_.f=_.e=_.d=_.c=_.b=null
_.r=0
_.$ti=a},
hI:function hI(a){this.a=a},
hJ:function hJ(a,b){var _=this
_.a=a
_.b=b
_.d=_.c=null},
W:function W(a,b){this.a=a
this.$ti=b},
dB:function dB(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=null
_.$ti=d},
bx:function bx(a,b){this.a=a
this.$ti=b},
dA:function dA(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=null
_.$ti=d},
dx:function dx(a){var _=this
_.a=0
_.f=_.e=_.d=_.c=_.b=null
_.r=0
_.$ti=a},
jf:function jf(a){this.a=a},
jg:function jg(a){this.a=a},
jh:function jh(a){this.a=a},
Z:function Z(){},
aQ:function aQ(){},
cr:function cr(){},
bo:function bo(){},
c8:function c8(a,b){var _=this
_.a=a
_.b=b
_.e=_.d=_.c=null},
d_:function d_(a){this.b=a},
h1:function h1(a,b,c){this.a=a
this.b=b
this.c=c},
er:function er(a,b,c){var _=this
_.a=a
_.b=b
_.c=c
_.d=null},
ec:function ec(a,b){this.a=a
this.c=b},
h9:function h9(a,b,c){this.a=a
this.b=b
this.c=c},
ha:function ha(a,b,c){var _=this
_.a=a
_.b=b
_.c=c
_.d=null},
iZ(a,b,c){},
bL(a){return a},
n3(a,b,c){A.iZ(a,b,c)
return c==null?new DataView(a,b):new DataView(a,b,c)},
jF(a){return new Uint8Array(a)},
ku(a,b,c){A.iZ(a,b,c)
return c==null?new Uint8Array(a,b):new Uint8Array(a,b,c)},
bK(a,b,c){if(a>>>0!==a||a>=c)throw A.f(A.j8(b,a))},
o9(a,b,c){var s
if(!(a>>>0!==a))if(b==null)s=a>c
else s=b>>>0!==b||a>b||b>c
else s=!0
if(s)throw A.f(A.pa(a,b,c))
if(b==null)return c
return b},
bX:function bX(){},
cN:function cN(){},
dM:function dM(){},
iN:function iN(a){this.a=a},
dG:function dG(){},
cO:function cO(){},
dK:function dK(){},
dL:function dL(){},
dH:function dH(){},
dI:function dI(){},
fi:function fi(){},
dJ:function dJ(){},
fj:function fj(){},
fk:function fk(){},
fl:function fl(){},
dN:function dN(){},
dO:function dO(){},
ez:function ez(){},
eA:function eA(){},
eB:function eB(){},
eC:function eC(){},
jJ(a,b){var s=b.c
return s==null?b.c=A.eM(a,"kk",[b.x]):s},
kB(a){var s=a.w
if(s===6||s===7)return A.kB(a.x)
return s===11||s===12},
nc(a){return a.as},
hq(a,b){var s,r=b.length
for(s=0;s<r;++s)if(!a[s].b(b[s]))return!1
return!0},
at(a){return A.iM(v.typeUniverse,a,!1)},
cv(a1,a2,a3,a4){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0=a2.w
switch(a0){case 5:case 1:case 2:case 3:case 4:return a2
case 6:s=a2.x
r=A.cv(a1,s,a3,a4)
if(r===s)return a2
return A.kS(a1,r,!0)
case 7:s=a2.x
r=A.cv(a1,s,a3,a4)
if(r===s)return a2
return A.kR(a1,r,!0)
case 8:q=a2.y
p=A.d7(a1,q,a3,a4)
if(p===q)return a2
return A.eM(a1,a2.x,p)
case 9:o=a2.x
n=A.cv(a1,o,a3,a4)
m=a2.y
l=A.d7(a1,m,a3,a4)
if(n===o&&l===m)return a2
return A.jR(a1,n,l)
case 10:k=a2.x
j=a2.y
i=A.d7(a1,j,a3,a4)
if(i===j)return a2
return A.kT(a1,k,i)
case 11:h=a2.x
g=A.cv(a1,h,a3,a4)
f=a2.y
e=A.oT(a1,f,a3,a4)
if(g===h&&e===f)return a2
return A.kQ(a1,g,e)
case 12:d=a2.y
a4+=d.length
c=A.d7(a1,d,a3,a4)
o=a2.x
n=A.cv(a1,o,a3,a4)
if(c===d&&n===o)return a2
return A.jS(a1,n,c,!0)
case 13:b=a2.x
if(b<a4)return a2
a=a3[b-a4]
if(a==null)return a2
return a
default:throw A.f(A.eU("Attempted to substitute unexpected RTI kind "+a0))}},
d7(a,b,c,d){var s,r,q,p,o=b.length,n=A.iS(o)
for(s=!1,r=0;r<o;++r){q=b[r]
p=A.cv(a,q,c,d)
if(p!==q)s=!0
n[r]=p}return s?n:b},
oU(a,b,c,d){var s,r,q,p,o,n,m=b.length,l=A.iS(m)
for(s=!1,r=0;r<m;r+=3){q=b[r]
p=b[r+1]
o=b[r+2]
n=A.cv(a,o,c,d)
if(n!==o)s=!0
l.splice(r,3,q,p,n)}return s?l:b},
oT(a,b,c,d){var s,r=b.a,q=A.d7(a,r,c,d),p=b.b,o=A.d7(a,p,c,d),n=b.c,m=A.oU(a,n,c,d)
if(q===r&&o===p&&m===n)return b
s=new A.h5()
s.a=q
s.b=o
s.c=m
return s},
h(a,b){a[v.arrayRti]=b
return a},
k_(a){var s=a.$S
if(s!=null){if(typeof s=="number")return A.pj(s)
return a.$S()}return null},
pn(a,b){var s
if(A.kB(b))if(a instanceof A.bP){s=A.k_(a)
if(s!=null)return s}return A.o(a)},
o(a){if(a instanceof A.F)return A.x(a)
if(Array.isArray(a))return A.U(a)
return A.jW(J.cw(a))},
U(a){var s=a[v.arrayRti],r=t.dG
if(s==null)return r
if(s.constructor!==r.constructor)return r
return s},
x(a){var s=a.$ti
return s!=null?s:A.jW(a)},
jW(a){var s=a.constructor,r=s.$ccache
if(r!=null)return r
return A.oo(a,s)},
oo(a,b){var s=a instanceof A.bP?Object.getPrototypeOf(Object.getPrototypeOf(a)).constructor:b,r=A.nW(v.typeUniverse,s.name)
b.$ccache=r
return r},
pj(a){var s,r=v.types,q=r[a]
if(typeof q=="string"){s=A.iM(v.typeUniverse,q,!1)
r[a]=s
return s}return q},
aJ(a){return A.bp(A.x(a))},
jY(a){var s
if(a instanceof A.Z)return a.cr()
s=a instanceof A.bP?A.k_(a):null
if(s!=null)return s
if(t.aJ.b(a))return J.kb(a).a
if(Array.isArray(a))return A.U(a)
return A.o(a)},
bp(a){var s=a.r
return s==null?a.r=new A.hb(a):s},
pb(a,b){var s,r,q=b,p=q.length
if(p===0)return t.aK
if(0>=p)return A.b(q,0)
s=A.eO(v.typeUniverse,A.jY(q[0]),"@<0>")
for(r=1;r<p;++r){if(!(r<q.length))return A.b(q,r)
s=A.kV(v.typeUniverse,s,A.jY(q[r]))}return A.eO(v.typeUniverse,s,a)},
aU(a){return A.bp(A.iM(v.typeUniverse,a,!1))},
on(a){var s=this
s.b=A.oS(s)
return s.b(a)},
oS(a){var s,r,q,p,o
if(a===t.K)return A.oy
if(A.cx(a))return A.oC
s=a.w
if(s===6)return A.ok
if(s===1)return A.lc
if(s===7)return A.ot
r=A.oQ(a)
if(r!=null)return r
if(s===8){q=a.x
if(a.y.every(A.cx)){a.f="$i"+q
if(q==="m")return A.ow
if(a===t.m)return A.ov
return A.oB}}else if(s===10){p=A.p6(a.x,a.y)
o=p==null?A.lc:p
return o==null?A.ho(o):o}return A.oi},
oQ(a){if(a.w===8){if(a===t.S)return A.la
if(a===t.i||a===t.cZ)return A.ox
if(a===t.N)return A.oA
if(a===t.k4)return A.jX}return null},
om(a){var s=this,r=A.oh
if(A.cx(s))r=A.o5
else if(s===t.K)r=A.ho
else if(A.db(s)){r=A.oj
if(s===t.aV)r=A.o3
else if(s===t.w)r=A.jU
else if(s===t.fU)r=A.o1
else if(s===t.jh)r=A.l0
else if(s===t.jX)r=A.o2
else if(s===t.mU)r=A.o4}else if(s===t.S)r=A.ba
else if(s===t.N)r=A.q
else if(s===t.k4)r=A.o0
else if(s===t.cZ)r=A.l_
else if(s===t.i)r=A.cu
else if(s===t.m)r=A.kZ
s.a=r
return s.a(a)},
oi(a){var s=this
if(a==null)return A.db(s)
return A.ls(v.typeUniverse,A.pn(a,s),s)},
ok(a){if(a==null)return!0
return this.x.b(a)},
oB(a){var s,r=this
if(a==null)return A.db(r)
s=r.f
if(a instanceof A.F)return!!a[s]
return!!J.cw(a)[s]},
ow(a){var s,r=this
if(a==null)return A.db(r)
if(typeof a!="object")return!1
if(Array.isArray(a))return!0
s=r.f
if(a instanceof A.F)return!!a[s]
return!!J.cw(a)[s]},
ov(a){var s=this
if(a==null)return!1
if(typeof a=="object"){if(a instanceof A.F)return!!a[s.f]
return!0}if(typeof a=="function")return!0
return!1},
lb(a){if(typeof a=="object"){if(a instanceof A.F)return t.m.b(a)
return!0}if(typeof a=="function")return!0
return!1},
oh(a){var s=this
if(a==null){if(A.db(s))return a}else if(s.b(a))return a
throw A.a3(A.l6(a,s),new Error())},
oj(a){var s=this
if(a==null||s.b(a))return a
throw A.a3(A.l6(a,s),new Error())},
l6(a,b){return new A.d5("TypeError: "+A.kK(a,A.as(b,null)))},
lm(a,b,c,d){if(A.ls(v.typeUniverse,a,b))return a
throw A.a3(A.nO("The type argument '"+A.as(a,null)+"' is not a subtype of the type variable bound '"+A.as(b,null)+"' of type variable '"+c+"' in '"+d+"'."),new Error())},
kK(a,b){return A.hB(a)+": type '"+A.as(A.jY(a),null)+"' is not a subtype of type '"+b+"'"},
nO(a){return new A.d5("TypeError: "+a)},
aS(a,b){return new A.d5("TypeError: "+A.kK(a,b))},
ot(a){var s=this
return s.x.b(a)||A.jJ(v.typeUniverse,s).b(a)},
oy(a){return a!=null},
ho(a){if(a!=null)return a
throw A.a3(A.aS(a,"Object"),new Error())},
oC(a){return!0},
o5(a){return a},
lc(a){return!1},
jX(a){return!0===a||!1===a},
o0(a){if(!0===a)return!0
if(!1===a)return!1
throw A.a3(A.aS(a,"bool"),new Error())},
o1(a){if(!0===a)return!0
if(!1===a)return!1
if(a==null)return a
throw A.a3(A.aS(a,"bool?"),new Error())},
cu(a){if(typeof a=="number")return a
throw A.a3(A.aS(a,"double"),new Error())},
o2(a){if(typeof a=="number")return a
if(a==null)return a
throw A.a3(A.aS(a,"double?"),new Error())},
la(a){return typeof a=="number"&&Math.floor(a)===a},
ba(a){if(typeof a=="number"&&Math.floor(a)===a)return a
throw A.a3(A.aS(a,"int"),new Error())},
o3(a){if(typeof a=="number"&&Math.floor(a)===a)return a
if(a==null)return a
throw A.a3(A.aS(a,"int?"),new Error())},
ox(a){return typeof a=="number"},
l_(a){if(typeof a=="number")return a
throw A.a3(A.aS(a,"num"),new Error())},
l0(a){if(typeof a=="number")return a
if(a==null)return a
throw A.a3(A.aS(a,"num?"),new Error())},
oA(a){return typeof a=="string"},
q(a){if(typeof a=="string")return a
throw A.a3(A.aS(a,"String"),new Error())},
jU(a){if(typeof a=="string")return a
if(a==null)return a
throw A.a3(A.aS(a,"String?"),new Error())},
kZ(a){if(A.lb(a))return a
throw A.a3(A.aS(a,"JSObject"),new Error())},
o4(a){if(a==null)return a
if(A.lb(a))return a
throw A.a3(A.aS(a,"JSObject?"),new Error())},
lf(a,b){var s,r,q
for(s="",r="",q=0;q<a.length;++q,r=", ")s+=r+A.as(a[q],b)
return s},
oP(a,b){var s,r,q,p,o,n,m=a.x,l=a.y
if(""===m)return"("+A.lf(l,b)+")"
s=l.length
r=m.split(",")
q=r.length-s
for(p="(",o="",n=0;n<s;++n,o=", "){p+=o
if(q===0)p+="{"
p+=A.as(l[n],b)
if(q>=0)p+=" "+r[q];++q}return p+"})"},
l7(a3,a4,a5){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1=", ",a2=null
if(a5!=null){s=a5.length
if(a4==null)a4=A.h([],t.s)
else a2=a4.length
r=a4.length
for(q=s;q>0;--q)B.a.i(a4,"T"+(r+q))
for(p=t.iD,o="<",n="",q=0;q<s;++q,n=a1){m=a4.length
l=m-1-q
if(!(l>=0))return A.b(a4,l)
o=o+n+a4[l]
k=a5[q]
j=k.w
if(!(j===2||j===3||j===4||j===5||k===p))o+=" extends "+A.as(k,a4)}o+=">"}else o=""
p=a3.x
i=a3.y
h=i.a
g=h.length
f=i.b
e=f.length
d=i.c
c=d.length
b=A.as(p,a4)
for(a="",a0="",q=0;q<g;++q,a0=a1)a+=a0+A.as(h[q],a4)
if(e>0){a+=a0+"["
for(a0="",q=0;q<e;++q,a0=a1)a+=a0+A.as(f[q],a4)
a+="]"}if(c>0){a+=a0+"{"
for(a0="",q=0;q<c;q+=3,a0=a1){a+=a0
if(d[q+1])a+="required "
a+=A.as(d[q+2],a4)+" "+d[q]}a+="}"}if(a2!=null){a4.toString
a4.length=a2}return o+"("+a+") => "+b},
as(a,b){var s,r,q,p,o,n,m,l=a.w
if(l===5)return"erased"
if(l===2)return"dynamic"
if(l===3)return"void"
if(l===1)return"Never"
if(l===4)return"any"
if(l===6){s=a.x
r=A.as(s,b)
q=s.w
return(q===11||q===12?"("+r+")":r)+"?"}if(l===7)return"FutureOr<"+A.as(a.x,b)+">"
if(l===8){p=A.oY(a.x)
o=a.y
return o.length>0?p+("<"+A.lf(o,b)+">"):p}if(l===10)return A.oP(a,b)
if(l===11)return A.l7(a,b,null)
if(l===12)return A.l7(a.x,b,a.y)
if(l===13){n=a.x
m=b.length
n=m-1-n
if(!(n>=0&&n<m))return A.b(b,n)
return b[n]}return"?"},
oY(a){var s=A.lP(a)
if(s!=null)return s
return"minified:"+a},
nX(a,b){var s=a.tR[b]
while(typeof s=="string")s=a.tR[s]
return s},
nW(a,b){var s,r,q,p,o,n=a.eT,m=n[b]
if(m==null)return A.iM(a,b,!1)
else if(typeof m=="number"){s=m
r=A.eN(a,5,"#")
q=A.iS(s)
for(p=0;p<s;++p)q[p]=r
o=A.eM(a,b,q)
n[b]=o
return o}else return m},
nV(a,b){return A.kX(a.tR,b)},
nU(a,b){return A.kX(a.eT,b)},
iM(a,b,c){var s,r=a.eC,q=r.get(b)
if(q!=null)return q
s=A.kU(a,null,b,!1)
r.set(b,s)
return s},
eO(a,b,c){var s,r,q=b.z
if(q==null)q=b.z=new Map()
s=q.get(c)
if(s!=null)return s
r=A.kU(a,b,c,!0)
q.set(c,r)
return r},
kV(a,b,c){var s,r,q,p=b.Q
if(p==null)p=b.Q=new Map()
s=c.as
r=p.get(s)
if(r!=null)return r
q=A.jR(a,b,c.w===9?c.y:[c])
p.set(s,q)
return q},
kU(a,b,c,d){return A.nE(A.ny(a,b,c,d))},
c2(a,b){b.a=A.om
b.b=A.on
return b},
eN(a,b,c){var s,r,q=a.eC.get(c)
if(q!=null)return q
s=new A.b4(null,null)
s.w=b
s.as=c
r=A.c2(a,s)
a.eC.set(c,r)
return r},
kS(a,b,c){var s,r=b.as+"?",q=a.eC.get(r)
if(q!=null)return q
s=A.nS(a,b,r,c)
a.eC.set(r,s)
return s},
nS(a,b,c,d){var s,r,q
if(d){s=b.w
r=!0
if(!A.cx(b))if(!(b===t.P||b===t.T))if(s!==6)r=s===7&&A.db(b.x)
if(r)return b
else if(s===1)return t.P}q=new A.b4(null,null)
q.w=6
q.x=b
q.as=c
return A.c2(a,q)},
kR(a,b,c){var s,r=b.as+"/",q=a.eC.get(r)
if(q!=null)return q
s=A.nQ(a,b,r,c)
a.eC.set(r,s)
return s},
nQ(a,b,c,d){var s,r
if(d){s=b.w
if(A.cx(b)||b===t.K)return b
else if(s===1)return A.eM(a,"kk",[b])
else if(b===t.P||b===t.T)return t.gK}r=new A.b4(null,null)
r.w=7
r.x=b
r.as=c
return A.c2(a,r)},
nT(a,b){var s,r,q=""+b+"^",p=a.eC.get(q)
if(p!=null)return p
s=new A.b4(null,null)
s.w=13
s.x=b
s.as=q
r=A.c2(a,s)
a.eC.set(q,r)
return r},
eL(a){var s,r,q,p=a.length
for(s="",r="",q=0;q<p;++q,r=",")s+=r+a[q].as
return s},
nP(a){var s,r,q,p,o,n=a.length
for(s="",r="",q=0;q<n;q+=3,r=","){p=a[q]
o=a[q+1]?"!":":"
s+=r+p+o+a[q+2].as}return s},
eM(a,b,c){var s,r,q,p=b
if(c.length>0)p+="<"+A.eL(c)+">"
s=a.eC.get(p)
if(s!=null)return s
r=new A.b4(null,null)
r.w=8
r.x=b
r.y=c
if(c.length>0)r.c=c[0]
r.as=p
q=A.c2(a,r)
a.eC.set(p,q)
return q},
jR(a,b,c){var s,r,q,p,o,n
if(b.w===9){s=b.x
r=b.y.concat(c)}else{r=c
s=b}q=s.as+(";<"+A.eL(r)+">")
p=a.eC.get(q)
if(p!=null)return p
o=new A.b4(null,null)
o.w=9
o.x=s
o.y=r
o.as=q
n=A.c2(a,o)
a.eC.set(q,n)
return n},
kT(a,b,c){var s,r,q="+"+(b+"("+A.eL(c)+")"),p=a.eC.get(q)
if(p!=null)return p
s=new A.b4(null,null)
s.w=10
s.x=b
s.y=c
s.as=q
r=A.c2(a,s)
a.eC.set(q,r)
return r},
kQ(a,b,c){var s,r,q,p,o,n=b.as,m=c.a,l=m.length,k=c.b,j=k.length,i=c.c,h=i.length,g="("+A.eL(m)
if(j>0){s=l>0?",":""
g+=s+"["+A.eL(k)+"]"}if(h>0){s=l>0?",":""
g+=s+"{"+A.nP(i)+"}"}r=n+(g+")")
q=a.eC.get(r)
if(q!=null)return q
p=new A.b4(null,null)
p.w=11
p.x=b
p.y=c
p.as=r
o=A.c2(a,p)
a.eC.set(r,o)
return o},
jS(a,b,c,d){var s,r=b.as+("<"+A.eL(c)+">"),q=a.eC.get(r)
if(q!=null)return q
s=A.nR(a,b,c,r,d)
a.eC.set(r,s)
return s},
nR(a,b,c,d,e){var s,r,q,p,o,n,m,l
if(e){s=c.length
r=A.iS(s)
for(q=0,p=0;p<s;++p){o=c[p]
if(o.w===1){r[p]=o;++q}}if(q>0){n=A.cv(a,b,r,0)
m=A.d7(a,c,r,0)
return A.jS(a,n,m,c!==m)}}l=new A.b4(null,null)
l.w=12
l.x=b
l.y=c
l.as=d
return A.c2(a,l)},
ny(a,b,c,d){return{u:a,e:b,r:c,s:[],p:0,n:d}},
nE(a){var s,r,q,p,o,n,m,l=a.r,k=a.s
for(s=l.length,r=0;r<s;){q=l.charCodeAt(r)
if(q>=48&&q<=57)r=A.nA(r+1,q,l,k)
else if((((q|32)>>>0)-97&65535)<26||q===95||q===36||q===124)r=A.kM(a,r,l,k,!1)
else if(q===46)r=A.kM(a,r,l,k,!0)
else{++r
switch(q){case 44:break
case 58:k.push(!1)
break
case 33:k.push(!0)
break
case 59:k.push(A.cq(a.u,a.e,k.pop()))
break
case 94:k.push(A.nT(a.u,k.pop()))
break
case 35:k.push(A.eN(a.u,5,"#"))
break
case 64:k.push(A.eN(a.u,2,"@"))
break
case 126:k.push(A.eN(a.u,3,"~"))
break
case 60:k.push(a.p)
a.p=k.length
break
case 62:A.nC(a,k)
break
case 38:A.nB(a,k)
break
case 63:p=a.u
k.push(A.kS(p,A.cq(p,a.e,k.pop()),a.n))
break
case 47:p=a.u
k.push(A.kR(p,A.cq(p,a.e,k.pop()),a.n))
break
case 40:k.push(-3)
k.push(a.p)
a.p=k.length
break
case 41:A.nz(a,k)
break
case 91:k.push(a.p)
a.p=k.length
break
case 93:o=k.splice(a.p)
A.kN(a.u,a.e,o)
a.p=k.pop()
k.push(o)
k.push(-1)
break
case 123:k.push(a.p)
a.p=k.length
break
case 125:o=k.splice(a.p)
A.nF(a.u,a.e,o)
a.p=k.pop()
k.push(o)
k.push(-2)
break
case 43:n=l.indexOf("(",r)
k.push(l.substring(r,n))
k.push(-4)
k.push(a.p)
a.p=k.length
r=n+1
break
default:throw"Bad character "+q}}}m=k.pop()
return A.cq(a.u,a.e,m)},
nA(a,b,c,d){var s,r,q=b-48
for(s=c.length;a<s;++a){r=c.charCodeAt(a)
if(!(r>=48&&r<=57))break
q=q*10+(r-48)}d.push(q)
return a},
kM(a,b,c,d,e){var s,r,q,p,o,n,m=b+1
for(s=c.length;m<s;++m){r=c.charCodeAt(m)
if(r===46){if(e)break
e=!0}else{if(!((((r|32)>>>0)-97&65535)<26||r===95||r===36||r===124))q=r>=48&&r<=57
else q=!0
if(!q)break}}p=c.substring(b,m)
if(e){s=a.u
o=a.e
if(o.w===9)o=o.x
n=A.nX(s,o.x)[p]
if(n==null)A.Q('No "'+p+'" in "'+A.nc(o)+'"')
d.push(A.eO(s,o,n))}else d.push(p)
return m},
nC(a,b){var s,r=a.u,q=A.kL(a,b),p=b.pop()
if(typeof p=="string")b.push(A.eM(r,p,q))
else{s=A.cq(r,a.e,p)
switch(s.w){case 11:b.push(A.jS(r,s,q,a.n))
break
default:b.push(A.jR(r,s,q))
break}}},
nz(a,b){var s,r,q,p=a.u,o=b.pop(),n=null,m=null
if(typeof o=="number")switch(o){case-1:n=b.pop()
break
case-2:m=b.pop()
break
default:b.push(o)
break}else b.push(o)
s=A.kL(a,b)
o=b.pop()
switch(o){case-3:o=b.pop()
if(n==null)n=p.sEA
if(m==null)m=p.sEA
r=A.cq(p,a.e,o)
q=new A.h5()
q.a=s
q.b=n
q.c=m
b.push(A.kQ(p,r,q))
return
case-4:b.push(A.kT(p,b.pop(),s))
return
default:throw A.f(A.eU("Unexpected state under `()`: "+A.i(o)))}},
nB(a,b){var s=b.pop()
if(0===s){b.push(A.eN(a.u,1,"0&"))
return}if(1===s){b.push(A.eN(a.u,4,"1&"))
return}throw A.f(A.eU("Unexpected extended operation "+A.i(s)))},
kL(a,b){var s=b.splice(a.p)
A.kN(a.u,a.e,s)
a.p=b.pop()
return s},
cq(a,b,c){if(typeof c=="string")return A.eM(a,c,a.sEA)
else if(typeof c=="number"){b.toString
return A.nD(a,b,c)}else return c},
kN(a,b,c){var s,r=c.length
for(s=0;s<r;++s)c[s]=A.cq(a,b,c[s])},
nF(a,b,c){var s,r=c.length
for(s=2;s<r;s+=3)c[s]=A.cq(a,b,c[s])},
nD(a,b,c){var s,r,q=b.w
if(q===9){if(c===0)return b.x
s=b.y
r=s.length
if(c<=r)return s[c-1]
c-=r
b=b.x
q=b.w}else if(c===0)return b
if(q!==8)throw A.f(A.eU("Indexed base must be an interface type"))
s=b.y
if(c<=s.length)return s[c-1]
throw A.f(A.eU("Bad index "+c+" for "+b.k(0)))},
ls(a,b,c){var s,r=b.d
if(r==null)r=b.d=new Map()
s=r.get(c)
if(s==null){s=A.a9(a,b,null,c,null)
r.set(c,s)}return s},
a9(a,b,c,d,e){var s,r,q,p,o,n,m,l,k,j,i
if(b===d)return!0
if(A.cx(d))return!0
s=b.w
if(s===4)return!0
if(A.cx(b))return!1
if(b.w===1)return!0
r=s===13
if(r)if(A.a9(a,c[b.x],c,d,e))return!0
q=d.w
p=t.P
if(b===p||b===t.T){if(q===7)return A.a9(a,b,c,d.x,e)
return d===p||d===t.T||q===6}if(d===t.K){if(s===7)return A.a9(a,b.x,c,d,e)
return s!==6}if(s===7){if(!A.a9(a,b.x,c,d,e))return!1
return A.a9(a,A.jJ(a,b),c,d,e)}if(s===6)return A.a9(a,p,c,d,e)&&A.a9(a,b.x,c,d,e)
if(q===7){if(A.a9(a,b,c,d.x,e))return!0
return A.a9(a,b,c,A.jJ(a,d),e)}if(q===6)return A.a9(a,b,c,p,e)||A.a9(a,b,c,d.x,e)
if(r)return!1
p=s!==11
if((!p||s===12)&&d===t.b)return!0
o=s===10
if(o&&d===t.lZ)return!0
if(q===12){if(b===t.dY)return!0
if(s!==12)return!1
n=b.y
m=d.y
l=n.length
if(l!==m.length)return!1
c=c==null?n:n.concat(c)
e=e==null?m:m.concat(e)
for(k=0;k<l;++k){j=n[k]
i=m[k]
if(!A.a9(a,j,c,i,e)||!A.a9(a,i,e,j,c))return!1}return A.l9(a,b.x,c,d.x,e)}if(q===11){if(b===t.dY)return!0
if(p)return!1
return A.l9(a,b,c,d,e)}if(s===8){if(q!==8)return!1
return A.ou(a,b,c,d,e)}if(o&&q===10)return A.oz(a,b,c,d,e)
return!1},
l9(a3,a4,a5,a6,a7){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2
if(!A.a9(a3,a4.x,a5,a6.x,a7))return!1
s=a4.y
r=a6.y
q=s.a
p=r.a
o=q.length
n=p.length
if(o>n)return!1
m=n-o
l=s.b
k=r.b
j=l.length
i=k.length
if(o+j<n+i)return!1
for(h=0;h<o;++h){g=q[h]
if(!A.a9(a3,p[h],a7,g,a5))return!1}for(h=0;h<m;++h){g=l[h]
if(!A.a9(a3,p[o+h],a7,g,a5))return!1}for(h=0;h<i;++h){g=l[m+h]
if(!A.a9(a3,k[h],a7,g,a5))return!1}f=s.c
e=r.c
d=f.length
c=e.length
for(b=0,a=0;a<c;a+=3){a0=e[a]
for(;;){if(b>=d)return!1
a1=f[b]
b+=3
if(a0<a1)return!1
a2=f[b-2]
if(a1<a0){if(a2)return!1
continue}g=e[a+1]
if(a2&&!g)return!1
g=f[b-1]
if(!A.a9(a3,e[a+2],a7,g,a5))return!1
break}}while(b<d){if(f[b+1])return!1
b+=3}return!0},
ou(a,b,c,d,e){var s,r,q,p,o,n=b.x,m=d.x
while(n!==m){s=a.tR[n]
if(s==null)return!1
if(typeof s=="string"){n=s
continue}r=s[m]
if(r==null)return!1
q=r.length
p=q>0?new Array(q):v.typeUniverse.sEA
for(o=0;o<q;++o)p[o]=A.eO(a,b,r[o])
return A.kY(a,p,null,c,d.y,e)}return A.kY(a,b.y,null,c,d.y,e)},
kY(a,b,c,d,e,f){var s,r=b.length
for(s=0;s<r;++s)if(!A.a9(a,b[s],d,e[s],f))return!1
return!0},
oz(a,b,c,d,e){var s,r=b.y,q=d.y,p=r.length
if(p!==q.length)return!1
if(b.x!==d.x)return!1
for(s=0;s<p;++s)if(!A.a9(a,r[s],c,q[s],e))return!1
return!0},
db(a){var s=a.w,r=!0
if(!(a===t.P||a===t.T))if(!A.cx(a))if(s!==6)r=s===7&&A.db(a.x)
return r},
cx(a){var s=a.w
return s===2||s===3||s===4||s===5||a===t.iD},
kX(a,b){var s,r,q=Object.keys(b),p=q.length
for(s=0;s<p;++s){r=q[s]
a[r]=b[r]}},
iS(a){return a>0?new Array(a):v.typeUniverse.sEA},
b4:function b4(a,b){var _=this
_.a=a
_.b=b
_.r=_.f=_.d=_.c=null
_.w=0
_.as=_.Q=_.z=_.y=_.x=null},
h5:function h5(){this.c=this.b=this.a=null},
hb:function hb(a){this.a=a},
h4:function h4(){},
d5:function d5(a){this.a=a},
kP(a,b,c){return 0},
ar:function ar(a,b){var _=this
_.a=a
_.e=_.d=_.c=_.b=null
_.$ti=b},
aR:function aR(a,b){this.a=a
this.$ti=b},
mZ(a,b){return new A.b0(a.h("@<0>").l(b).h("b0<1,2>"))},
n_(a,b,c){return b.h("@<0>").l(c).h("jC<1,2>").a(A.lo(a,new A.b0(b.h("@<0>").l(c).h("b0<1,2>"))))},
D(a,b){return new A.b0(a.h("@<0>").l(b).h("b0<1,2>"))},
by(a){return new A.bI(a.h("bI<0>"))},
kr(a,b){return b.h("jD<0>").a(A.pg(a,new A.bI(b.h("bI<0>"))))},
jQ(){var s=Object.create(null)
s["<non-identifier-key>"]=s
delete s["<non-identifier-key>"]
return s},
nx(a,b,c){var s=new A.cp(a,b,c.h("cp<0>"))
s.c=a.e
return s},
jE(a){var s,r
if(A.k2(a))return"{...}"
s=new A.bj("")
try{r={}
B.a.i($.aI,a)
s.a+="{"
r.a=!0
a.a0(0,new A.hL(r,s))
s.a+="}"}finally{if(0>=$.aI.length)return A.b($.aI,-1)
$.aI.pop()}r=s.a
return r.charCodeAt(0)==0?r:r},
n0(a){if(a<8)return 8
else if((a&a-1)!==0)return A.n1(a)
return a},
n1(a){var s
a=(a<<1>>>0)-1
for(;;a=s){s=(a&a-1)>>>0
if(s===0)return a}},
bI:function bI(a){var _=this
_.a=0
_.f=_.e=_.d=_.c=_.b=null
_.r=0
_.$ti=a},
ex:function ex(a){var _=this
_.a=0
_.f=_.e=_.d=_.c=_.b=null
_.r=0
_.$ti=a},
h6:function h6(a){this.a=a
this.c=this.b=null},
cp:function cp(a,b,c){var _=this
_.a=a
_.b=b
_.d=_.c=null
_.$ti=c},
c:function c(){},
cM:function cM(){},
hL:function hL(a,b){this.a=a
this.b=b},
dC:function dC(a,b){var _=this
_.a=a
_.d=_.c=_.b=0
_.$ti=b},
ey:function ey(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=null
_.$ti=e},
bC:function bC(){},
eK:function eK(){},
nZ(a,b,c){var s,r,q,p,o,n=c-b
if(n<=4096)s=$.m7()
else s=new Uint8Array(n)
for(r=a.length,q=0;q<n;++q){p=b+q
if(!(p<r))return A.b(a,p)
o=a[p]
if((o&255)!==o)o=255
s[q]=o}return s},
nY(a,b,c,d){var s=a?$.m6():$.m5()
if(s==null)return null
if(0===c&&d===b.length)return A.kW(s,b)
return A.kW(s,b.subarray(c,d))},
kW(a,b){var s,r
try{s=a.decode(b)
return s}catch(r){}return null},
nl(a,b,c,d,a0,a1){var s,r,q,p,o,n,m,l,k,j,i="Invalid encoding before padding",h="Invalid character",g=B.e.Y(a1,2),f=a1&3,e=$.m4()
for(s=a.length,r=e.length,q=d.$flags|0,p=b,o=0;p<c;++p){if(!(p<s))return A.b(a,p)
n=a.charCodeAt(p)
o|=n
m=n&127
if(!(m<r))return A.b(e,m)
l=e[m]
if(l>=0){g=(g<<6|l)&16777215
f=f+1&3
if(f===0){k=a0+1
q&2&&A.V(d)
m=d.length
if(!(a0<m))return A.b(d,a0)
d[a0]=g>>>16&255
a0=k+1
if(!(k<m))return A.b(d,k)
d[k]=g>>>8&255
k=a0+1
if(!(a0<m))return A.b(d,a0)
d[a0]=g&255
a0=k
g=0}continue}else if(l===-1&&f>1){if(o>127)break
if(f===3){if((g&3)!==0)throw A.f(A.aY(i,a,p))
k=a0+1
q&2&&A.V(d)
s=d.length
if(!(a0<s))return A.b(d,a0)
d[a0]=g>>>10
if(!(k<s))return A.b(d,k)
d[k]=g>>>2}else{if((g&15)!==0)throw A.f(A.aY(i,a,p))
q&2&&A.V(d)
if(!(a0<d.length))return A.b(d,a0)
d[a0]=g>>>4}j=(3-f)*3
if(n===37)j+=2
return A.kI(a,p+1,c,-j-1)}throw A.f(A.aY(h,a,p))}if(o>=0&&o<=127)return(g<<2|f)>>>0
for(p=b;p<c;++p){if(!(p<s))return A.b(a,p)
if(a.charCodeAt(p)>127)break}throw A.f(A.aY(h,a,p))},
nj(a,b,c,d){var s=A.nk(a,b,c),r=(d&3)+(s-b),q=B.e.Y(r,2)*3,p=r&3
if(p!==0&&s<c)q+=p-1
if(q>0)return new Uint8Array(q)
return $.m3()},
nk(a,b,c){var s,r=a.length,q=c,p=q,o=0
for(;;){if(!(p>b&&o<2))break
A:{--p
if(!(p>=0&&p<r))return A.b(a,p)
s=a.charCodeAt(p)
if(s===61){++o
q=p
break A}if((s|32)===100){if(p===b)break;--p
if(!(p>=0&&p<r))return A.b(a,p)
s=a.charCodeAt(p)}if(s===51){if(p===b)break;--p
if(!(p>=0&&p<r))return A.b(a,p)
s=a.charCodeAt(p)}if(s===37){++o
q=p
break A}break}}return q},
kI(a,b,c,d){var s,r,q
if(b===c)return d
s=-d-1
for(r=a.length;s>0;){if(!(b<r))return A.b(a,b)
q=a.charCodeAt(b)
if(s===3){if(q===61){s-=3;++b
break}if(q===37){--s;++b
if(b===c)break
if(!(b<r))return A.b(a,b)
q=a.charCodeAt(b)}else break}if((s>3?s-3:s)===2){if(q!==51)break;++b;--s
if(b===c)break
if(!(b<r))return A.b(a,b)
q=a.charCodeAt(b)}if((q|32)!==100)break;++b;--s
if(b===c)break}if(b!==c)throw A.f(A.aY("Invalid padding character",a,b))
return-s-1},
o_(a){switch(a){case 65:return"Missing extension byte"
case 67:return"Unexpected extension byte"
case 69:return"Invalid UTF-8 byte"
case 71:return"Overlong encoding"
case 73:return"Out of unicode range"
case 75:return"Encoded surrogate"
case 77:return"Unfinished UTF-8 octet sequence"
default:return""}},
iQ:function iQ(){},
iP:function iP(){},
eV:function eV(){},
iv:function iv(){this.a=0},
cE:function cE(){},
fO:function fO(){},
iR:function iR(a){this.b=0
this.c=a},
fN:function fN(a){this.a=a},
iO:function iO(a){this.a=a
this.b=16
this.c=0},
lq(a,b){var s=A.kx(a,b)
if(s!=null)return s
throw A.f(A.aY(a,null,null))},
bq(a){var s=A.dW(a)
if(s!=null)return s
throw A.f(A.aY("Invalid double",a,null))},
mL(a,b){a=A.a3(a,new Error())
if(a==null)a=A.ho(a)
a.stack=b.k(0)
throw a},
hK(a,b,c,d){var s,r=c?J.ko(a,d):J.kn(a,d)
if(a!==0&&b!=null)for(s=0;s<r.length;++s)r[s]=b
return r},
n2(a,b,c){var s,r,q=A.h([],c.h("w<0>"))
for(s=a.length,r=0;r<a.length;a.length===s||(0,A.z)(a),++r)B.a.i(q,c.a(a[r]))
q.$flags=1
return q},
al(a,b){var s,r
if(Array.isArray(a))return A.h(a.slice(0),b.h("w<0>"))
s=A.h([],b.h("w<0>"))
for(r=J.aj(a);r.p();)B.a.i(s,r.gB())
return s},
nd(a,b,c){var s,r
A.an(b,"start")
if(c!=null){s=c-b
if(s<0)throw A.f(A.a8(c,b,null,"end",null))
if(s===0)return""}r=A.ne(a,b,c)
return r},
ne(a,b,c){var s=a.length
if(b>=s)return""
return A.n7(a,b,c==null||c>s?s:c)},
ao(a,b){return new A.c8(a,A.jz(a,!1,b,!1,!1,""))},
kE(a,b,c){var s=J.aj(b)
if(!s.p())return a
if(c.length===0){do a+=A.i(s.gB())
while(s.p())}else{a+=A.i(s.gB())
while(s.p())a=a+c+A.i(s.gB())}return a},
hB(a){if(typeof a=="number"||A.jX(a)||a==null)return J.bO(a)
if(typeof a=="string")return JSON.stringify(a)
return A.ky(a)},
mM(a,b){A.d9(a,"error",t.K)
A.d9(b,"stackTrace",t.gl)
A.mL(a,b)},
eU(a){return new A.eT(a)},
eS(a){return new A.be(!1,null,null,a)},
jv(a,b,c){return new A.be(!0,a,b,c)},
df(a,b,c){return a},
jH(a,b){return new A.dX(null,null,!0,a,b,"Value not in range")},
a8(a,b,c,d,e){return new A.dX(b,c,!0,a,d,"Invalid value")},
jI(a,b,c,d){if(a<b||a>c)throw A.f(A.a8(a,b,c,d,null))
return a},
cS(a,b,c){if(0>a||a>c)throw A.f(A.a8(a,0,c,"start",null))
if(b!=null){if(a>b||b>c)throw A.f(A.a8(b,a,c,"end",null))
return b}return c},
an(a,b){if(a<0)throw A.f(A.a8(a,0,null,b,null))
return a},
f8(a,b,c,d,e){return new A.f7(b,!0,a,e,"Index out of range")},
ad(a){return new A.en(a)},
jO(a){return new A.fL(a)},
K(a){return new A.cg(a)},
ak(a){return new A.f0(a)},
hC(a){return new A.iA(a)},
aY(a,b,c){return new A.bT(a,b,c)},
mS(a,b,c){var s,r
if(A.k2(a)){if(b==="("&&c===")")return"(...)"
return b+"..."+c}s=A.h([],t.s)
B.a.i($.aI,a)
try{A.oD(a,s)}finally{if(0>=$.aI.length)return A.b($.aI,-1)
$.aI.pop()}r=A.kE(b,t.e7.a(s),", ")+c
return r.charCodeAt(0)==0?r:r},
hF(a,b,c){var s,r
if(A.k2(a))return b+"..."+c
s=new A.bj(b)
B.a.i($.aI,a)
try{r=s
r.a=A.kE(r.a,a,", ")}finally{if(0>=$.aI.length)return A.b($.aI,-1)
$.aI.pop()}s.a+=c
r=s.a
return r.charCodeAt(0)==0?r:r},
oD(a,b){var s,r,q,p,o,n,m,l=a.gE(a),k=0,j=0
for(;;){if(!(k<80||j<3))break
if(!l.p())return
s=A.i(l.gB())
B.a.i(b,s)
k+=s.length+2;++j}if(!l.p()){if(j<=5)return
if(0>=b.length)return A.b(b,-1)
r=b.pop()
if(0>=b.length)return A.b(b,-1)
q=b.pop()}else{p=l.gB();++j
if(!l.p()){if(j<=4){B.a.i(b,A.i(p))
return}r=A.i(p)
if(0>=b.length)return A.b(b,-1)
q=b.pop()
k+=r.length+2}else{o=l.gB();++j
for(;l.p();p=o,o=n){n=l.gB();++j
if(j>100){for(;;){if(!(k>75&&j>3))break
if(0>=b.length)return A.b(b,-1)
k-=b.pop().length+2;--j}B.a.i(b,"...")
return}}q=A.i(p)
r=A.i(o)
k+=r.length+q.length+4}}if(j>b.length+2){k+=5
m="..."}else m=null
for(;;){if(!(k>80&&b.length>3))break
if(0>=b.length)return A.b(b,-1)
k-=b.pop().length+2
if(m==null){k+=5
m="..."}}if(m!=null)B.a.i(b,m)
B.a.i(b,q)
B.a.i(b,r)},
G(a,b,c,d,e,f,g,h,i,j,k){var s
if(B.b===c){s=J.p(a)
b=J.p(b)
return A.bm(A.r(A.r($.bc(),s),b))}if(B.b===d){s=J.p(a)
b=J.p(b)
c=J.p(c)
return A.bm(A.r(A.r(A.r($.bc(),s),b),c))}if(B.b===e){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
return A.bm(A.r(A.r(A.r(A.r($.bc(),s),b),c),d))}if(B.b===f){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
return A.bm(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e))}if(B.b===g){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
return A.bm(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f))}if(B.b===h){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
g=J.p(g)
return A.bm(A.r(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f),g))}if(B.b===i){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
g=J.p(g)
h=J.p(h)
return A.bm(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f),g),h))}if(B.b===j){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
g=J.p(g)
h=J.p(h)
i=J.p(i)
return A.bm(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f),g),h),i))}if(B.b===k){s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
g=J.p(g)
h=J.p(h)
i=J.p(i)
j=J.p(j)
return A.bm(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f),g),h),i),j))}s=J.p(a)
b=J.p(b)
c=J.p(c)
d=J.p(d)
e=J.p(e)
f=J.p(f)
g=J.p(g)
h=J.p(h)
i=J.p(i)
j=J.p(j)
k=J.p(k)
k=A.bm(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r(A.r($.bc(),s),b),c),d),e),f),g),h),i),j),k))
return k},
ah(a){var s,r,q=$.bc()
for(s=a.length,r=0;r<a.length;a.length===s||(0,A.z)(a),++r)q=A.r(q,J.p(a[r]))
return A.bm(q)},
lI(a){A.pT(a)},
oa(a,b){return 65536+((a&1023)<<10)+(b&1023)},
iz:function iz(){},
R:function R(){},
eT:function eT(a){this.a=a},
el:function el(){},
be:function be(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
dX:function dX(a,b,c,d,e,f){var _=this
_.e=a
_.f=b
_.a=c
_.b=d
_.c=e
_.d=f},
f7:function f7(a,b,c,d,e){var _=this
_.f=a
_.a=b
_.b=c
_.c=d
_.d=e},
en:function en(a){this.a=a},
fL:function fL(a){this.a=a},
cg:function cg(a){this.a=a},
f0:function f0(a){this.a=a},
dQ:function dQ(){},
eb:function eb(){},
iA:function iA(a){this.a=a},
bT:function bT(a,b,c){this.a=a
this.b=b
this.c=c},
k:function k(){},
aq:function aq(a,b,c){this.a=a
this.b=b
this.$ti=c},
cc:function cc(){},
F:function F(){},
aO:function aO(a){this.a=a},
fA:function fA(a){var _=this
_.a=a
_.c=_.b=0
_.d=-1},
bj:function bj(a){this.a=a},
f2:function f2(a){this.$ti=a},
fe:function fe(a){this.$ti=a},
mK(a){return new A.f1(a.length,B.a.fT(a,0,new A.hy(),t.i),B.a.I(a,0))},
p4(a,b){var s,r,q,p,o,n,m,l,k,j,i,h,g,f=A.lw(a.a,null,!1,!1,!1,"",b,!1)
for(s=f.z,r=s.length,q=f.c,p=f.d,o=a.b,n=0,m=0,l=0;l<s.length;s.length===r||(0,A.z)(s),++l){k=s[l]
if(k.b!==B.ah)continue
j=k.d
j.toString
if(!(j>=0&&j<q.length))return A.b(q,j)
j=q[j].b
if(j==null)i=null
else{j=j.e
j=j==null?null:B.f.hg(j)
i=j}if(i==null)i=0
if(i>0){j=k.c
j.toString
if(!(j>=0&&j<p.length))return A.b(p,j)
j=p[j]
h=i-1
if(!(h<o.length))return A.b(o,h)
g=A.p5(j,o[h])
n+=g.a
m+=g.b}}return new A.ct(n,m)},
p5(a5,a6){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3=null,a4={}
a4.a=a4.b=a4.c=null
a4.c=a6.a
a4.b=a6.b
a4.a=a6.c
a4.d=B.G
a4.e=a4.f=0
s=new A.j7(a4)
a4.r=a4.w=0
r=new A.j5(a4)
q=new A.j6(a4,r)
for(p=a5.a,o=p.length,n=B.G,m=0,l=0,k=0;k<p.length;p.length===o||(0,A.z)(p),++k){j=p[k]
i=j instanceof A.ax
h=a3
if(i){g=j.b
f=j.c
h=f
e=g}else e=a3
if(i){n=new A.y(e,h)
r.$1(n);++a4.w
a4.f=0
continue}i=j instanceof A.ab
h=a3
if(i){g=j.b
f=j.c
h=f
e=g}else e=a3
if(i){q.$1(new A.y(e,h))
continue}if(j instanceof A.a6){d=a4.f
c=r.$1(new A.y(j.b,j.c))
if(typeof c!=="number")return A.je(c)
b=r.$1(new A.y(j.d,j.e))
if(typeof b!=="number")return A.je(b)
a=r.$1(new A.y(j.f,j.r))
if(typeof a!=="number")return A.je(a)
a0=d+c+b+a;++a4.w
a=2*a0
a4.r=a4.r+a
a1=1+2*Math.sqrt(a0/1.5)
a=s.$1(a)
if(typeof a!=="number")return a.c2()
m+=a1*(a+1)
l=Math.max(l,a1)
a4.f=0
continue}if(j instanceof A.cB){q.$1(n)
a4.f=0}}if(a4.b/a4.c<a4.e*1e-12)return B.e5
p=a4.w
o=s.$1(a4.r)
if(typeof o!=="number")return A.je(o)
a2=p+o
return new A.ct(a2,Math.min(m,l*a2))},
f1:function f1(a,b,c){this.a=a
this.b=b
this.c=c},
hy:function hy(){},
j7:function j7(a){this.a=a},
j5:function j5(a){this.a=a},
j6:function j6(a,b){this.a=a
this.b=b},
nf(a){return new A.ap(a)},
ap:function ap(a){this.a=a},
p_(a,b){var s,r,q,p,o=t.N,n=A.h([],t.Q),m=A.h([],t.lR),l=new A.iJ(a,b,A.lx(a,!0).gE(0),new A.i_(A.D(o,t.F),A.D(o,t.m0),A.D(o,t.n7),A.D(o,t.S)),B.am,n,A.by(o),new A.bj(""),new A.bj(""),m)
try{l.hb()}catch(s){if(A.js(s) instanceof A.fY){if(!l.ay)throw s}else throw s}n=l.d
r=new A.hd(n,A.by(t.i9),A.h([],t.jT),A.D(o,t.fh))
q=n.a
if(q!=null)r.he(q)
o=r.b
p=r.c+l.y
n=l.e8()
return new A.eD(n,new A.d1((p<=6291456?B.f.bM(p):6291456)*4,1e6-o))},
li(a,b,c){var s,r,q,p,o,n,m=null,l=A.h([],t.my)
for(s=J.aj(a.f),r=t.s,q=t.gS,p=t.cF;s.p();){o=s.gB()
if(o.f$==null)o.an()
n=o.f$
n.toString
if(n==="style")l.push(new A.a1(o.a,new A.bF(A.h(o.b.split(";"),r),q.a(new A.j4(b)),p).aC(0,";"),o.c,m,m,m,m))
else if(!b.I(0,n))l.push(o)}for(s=new A.bx(c,A.x(c).h("bx<1,2>")).gE(0);s.p();){r=s.d
l.push(new A.a1(r.a,r.b,B.I,m,m,m,m))}return new A.L(a.e,l,a.r,m,m,m,m,m,m,m)},
ob(a,b){var s,r,q,p,o,n,m,l=new A.c1(A.h([b],t.s),B.A),k=A.h([l],t.fc)
while(k.length!==0){s=B.a.gM(k)
r=s.b
q=s.a
p=q.length
if(r===p){if(s.c===0)s.c=1
s.d=B.f1
if(0>=k.length)return A.b(k,-1)
k.pop()
continue}if(!(r<p))return A.b(q,r)
o=q[r]
if(o==="SourceGraphic"||o==="SourceAlpha")n=1
else{m=a.j(0,o)
if(m==null||m.d===B.az)return 1
if(m.d===B.A){m.d=B.az
B.a.i(k,m)
continue}n=m.c}++s.b
if((s.c+=n)>16)throw A.f(B.eq)}return l.c},
o6(a){var s,r,q,p,o,n=t.N,m=A.D(n,n),l=new A.iX(m)
for(n=J.aj(a.f);n.p();){s=n.gB()
r=B.c.K(s.b)
if(s.f$==null)s.an()
s=s.f$
s.toString
if(s==="style")for(s=r.split(";"),q=s.length,p=0;p<q;++p){o=s[p].split(":")
if(o.length>1)l.$2(B.c.K(o[0]),B.c.K(o[1]))}else l.$2(s,r)}return m},
l1(a,b){if(b.length*3>65535&&B.L.ap(b).length>65535)throw A.f(A.nf("The SVG has a "+a+" of more than 65535 bytes"))},
l2(a){var s,r,q,p,o,n,m,l,k
if(a==null)return
for(s=a.length,r=0;r<s;){q=B.c.Z(a,"(",r)
p=q<0
o=p?"":B.c.G(a,r,q)
n=p?-1:B.c.Z(a,")",q+1)
if(o.length===0||n<0)throw A.f(B.en)
m=q+1
for(l=m;l<n;++l){if(!(l>=0&&l<s))return A.b(a,l)
k=a.charCodeAt(l)
if(k===32||k===44||k===45){p=l-1
if(!(p>=0))return A.b(a,p)
p=(a.charCodeAt(p)|32)!==101}else p=!1
if(p)m=l
else if(l-m>1000)throw A.f(B.em)}r=n+1}},
os(a){var s,r,q,p
if(!B.c.a3(a,"data:"))return!1
s=B.c.aq(a,"/")+1
r=B.c.aq(a,";")
if(r<s)return!0
q=B.c.G(a,s,r)
p=$.mq()
return B.e9.I(0,A.dd(q,p,"").toLowerCase())},
oO(a){var s,r,q,p,o,n,m=B.c.aq(a,",")+1,l=a.length,k=B.c.G(a,m,Math.min(m+32,l))
if(J.aC(k)===32&&J.mA(k,"iVBORw0KGgo"))try{r=B.a3.ap(A.q(k))
q=r.BYTES_PER_ELEMENT
p=A.cS(0,null,B.e.dY(r.byteLength,q))
s=J.mu(B.l.gJ(r),r.byteOffset+0*q,p*q)
r=J.k9(s,16,!1)
o=J.k9(s,20,!1)
return r*o}catch(n){if(!t.lW.b(A.js(n)))throw n}return l*3/4*10},
lg(a,b){var s,r
A:{s=null
if("path"===a){s=b.j(0,"d")
s=A.lG(s==null?"":s)
break A}if("polygon"===a||"polyline"===a){r=b.j(0,"points")
if(r==null)r=""
B:{if(""===r)break B
s=A.lG("M"+r)+1
break B}break A}if("rect"===a){s=b.j(0,"rx")==null&&b.j(0,"ry")==null?5:10
break A}if("circle"===a||"ellipse"===a){s=6
break A}if("line"===a){s=2
break A}break A}return s},
lG(a){var s,r,q,p,o,n,m,l,k,j={}
j.a=j.b=0
j.c=2
j.d=1
j.e=!1
s=new A.jp(j)
for(r=a.length,q=!1,p=0;p<r;++p){o=a.charCodeAt(p)
if(o>=48&&o<=57){if(!j.e){++j.a
j.e=!0
q=!1}}else{n=!0
if(o===46){if(!j.e||q)++j.a
j.e=!0
q=n}else{m=o|32
if(m===101&&j.e){l=p+1
if(l<r){m=a[l]
m=m==="-"||m==="+"}else m=!1
if(m)p=l
q=n}else if(o===45||o===43||o<=32||o===44)j.e=!1
else{s.$0()
A:{if(97===m){k=B.e3
break A}if(99===m){k=B.e4
break A}if(115===m||113===m){k=B.e2
break A}if(104===m||118===m){k=B.e0
break A}k=B.e1
break A}j.c=k.a
j.d=k.b
if(m===122)++j.b}}}}s.$0()
return j.b},
or(a){var s,r,q,p=A.h([],t.s),o=a.j(0,"stdDeviation")
if(o==null)o=""
o=B.c.aI(o,$.mb())
s=o.length
r=0
for(;r<o.length;o.length===s||(0,A.z)(o),++r){q=o[r]
if(q.length!==0)p.push(q)}return A.bk(p,0,A.d9(2,"count",t.S),t.N).fS(0,new A.j1())},
d6(a){var s,r
for(s=0;s<6;++s){r=B.dC[s]
a=A.lM(a,r,"",0)}return A.dW(B.c.K(a))},
iJ:function iJ(a,b,c,d,e,f,g,h,i,j){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.y=_.x=_.w=0
_.z=h
_.Q=i
_.as=0
_.at=j
_.ax=0
_.ay=!1},
iK:function iK(){},
iL:function iL(){},
j4:function j4(a){this.a=a},
c1:function c1(a,b){var _=this
_.a=a
_.c=_.b=0
_.d=b},
et:function et(a,b){this.a=a
this.b=b},
iX:function iX(a){this.a=a},
jp:function jp(a){this.a=a},
j1:function j1(){},
fF(a,b,c,d,e){var s=A.h([],t.Q)
return new A.bl(a,b,c.gq(c),A.o8(c),c.j(0,"fill"),c.j(0,"stroke"),c.j(0,"filter"),c.j(0,"clip-rule")==="evenodd",e,d,s)},
o8(a){var s={}
s.a=0
a.a0(0,new A.iY(s))
return s.a},
ci:function ci(a,b){this.a=a
this.b=b},
bl:function bl(a,b,c,d,e,f,g,h,i,j,k){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.Q=_.z=_.y=_.x=null
_.as=i
_.at=j
_.ax=0
_.ay=k},
iY:function iY(a){this.a=a},
b5:function b5(a){this.a=a
this.b=0},
i_:function i_(a,b,c,d){var _=this
_.a=null
_.b=a
_.c=b
_.d=c
_.e=d
_.f=0},
c0:function c0(a,b){this.a=a
this.b=b},
bJ:function bJ(a,b,c,d,e,f,g,h,i){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i},
hd:function hd(a,b,c,d){var _=this
_.a=a
_.b=1e6
_.d=_.c=0
_.e=!1
_.f=b
_.r=c
_.w=d
_.x=$},
iU:function iU(a){this.a=a},
iT:function iT(){},
pt(){var s,r=v.G,q=new A.jk(r)
if(typeof q=="function")A.Q(A.eS("Attempting to rewrap a JS function."))
s=function(a,b){return function(c){return a(b,c,arguments.length)}}(A.o7,q)
s[$.k5()]=q
r.onmessage=s
r.postMessage("0.2.1")},
jk:function jk(a){this.a=a},
jj:function jj(a){this.a=a},
po(a){return a===B.Y||a===B.Z||a===B.S||a===B.T},
pr(a){return a===B.a_||a===B.a0||a===B.U||a===B.V},
n6(){return new A.fr(B.t,B.v,B.v,B.v)},
H:function H(a,b){this.a=a
this.b=b},
i1:function i1(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=c},
fr:function fr(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.f=_.e=!1},
i0:function i0(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
Y:function Y(a,b){this.a=a
this.b=b},
bf:function bf(a,b){this.a=a
this.b=b},
n4(a){return new A.fo(a)},
fo:function fo(a){this.a=a},
l:function l(){},
e0:function e0(){},
B:function B(a,b,c,d){var _=this
_.e=a
_.a=b
_.b=c
_.$ti=d},
u:function u(a,b,c){this.e=a
this.a=b
this.b=c},
oW(){return A.Q(A.ad("Unsupported operation on parser reference"))},
n:function n(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.$ti=d},
bS:function bS(a,b){this.b=a
this.a=b},
ca(a,b,c,d,e){return new A.dD(b,!1,a,d.h("@<0>").l(e).h("dD<1,2>"))},
dD:function dD(a,b,c,d){var _=this
_.b=a
_.c=b
_.a=c
_.$ti=d},
lH(a,b,c,d){var s,r,q,p,o=B.c.a3(a,"^"),n=o?B.c.X(a,1):a,m=d?$.mi():$.mh()
A.jI(0,0,n.length,"start")
s=m.A(new A.bf(n,0)).gF()
r=A.lv(b?A.k0(s,d):s,d)
if(o)r=r instanceof A.bv?new A.bv(!r.a):new A.fm(r)
q=A.lO(a,d)
p=b?" (case-insensitive)":""
c="["+q+"]"+p+" expected"
return A.aK(r,c,d)},
l3(a){var s=A.aK(B.n,"input expected",a),r=t.N,q=t.d,p=A.ca(s,new A.j_(a),!1,r,q)
return A.kD(A.jG(A.bs(A.h([A.ce(A.aT(s,A.ll("-",!1,null,!1),s,r,r,r),new A.j0(a),r,r,r,q),p],t.fa),null,q),0,9007199254740991,q),new A.f4("end of input expected"),null,t.aI)},
j_:function j_(a){this.a=a},
j0:function j0(a){this.a=a},
aV:function aV(){},
e8:function e8(a){this.a=a},
bv:function bv(a){this.a=a},
ff:function ff(a,b,c){this.a=a
this.b=b
this.c=c},
fm:function fm(a){this.a=a},
S:function S(a,b){this.a=a
this.b=b},
fu:function fu(a){this.a=a},
fS:function fS(){},
lO(a,b){var s=b?new A.aO(a):new A.aL(a)
return s.bU(s,new A.jr(),t.N).bT(0)},
jr:function jr(){},
pv(a,b,c){var s=new A.aL(a),r=s.bU(s,new A.jo(),t.d)
return A.lv(b?A.k0(r,!1):r,!1)},
lv(a,b){var s,r,q,p,o,n,m,l,k,j=A.al(a,t.d)
j.$flags=1
s=j
B.a.c7(s,new A.jn())
r=A.h([],t.lU)
for(j=s.length,q=0;q<s.length;s.length===j||(0,A.z)(s),++q){p=s[q]
if(r.length===0)B.a.i(r,p)
else{o=B.a.gM(r)
n=o.b
if(n+1>=p.a){n=Math.max(n,p.b)
B.a.C(r,r.length-1,new A.S(o.a,n))}else B.a.i(r,p)}}j=r.length
if(j===0)return B.d4
else if(j===1){if(0>=j)return A.b(r,0)
m=r[0]
j=m.a
if(j<=0){n=b?1114111:65535
n=m.b>=n}else n=!1
if(n)return B.n
else if(j===m.b)return new A.e8(j)
else return m}else{l=B.e.Y(B.a.gM(r).b-B.a.gT(r).a+32,3)
j=r.length
if(l>1024&&j*8<l>>>3){j=new A.fu(new Uint32Array(2*j))
j.e_(r)
return j}j=B.a.gT(r)
n=B.a.gM(r)
k=B.e.Y(B.a.gM(r).b-B.a.gT(r).a+31+1,5)
j=new A.ff(j.a,n.b,new Uint32Array(k))
j.dZ(r)
return j}},
k0(a,b){return new A.aR(A.pc(a,b),t.mX)},
pc(a,b){return function(){var s=a,r=b
var q=0,p=1,o=[],n,m,l,k,j,i,h,g,f
return function $async$k0(c,d,e){if(d===1){o.push(e)
q=p}for(;;)switch(q){case 0:n=J.aj(s)
case 2:if(!n.p()){q=3
break}m=n.gB()
q=4
return c.b=m,1
case 4:l=m.a
if(l<=0){k=m.b
k=k>=(r?1114111:65535)}else k=!1
if(k){q=2
break}m=m.b
case 5:if(!(l<=m)){q=7
break}j=A.bB(l)
i=j.toLowerCase()
h=j.toUpperCase()
g=r?new A.aO(i):new A.aL(i)
q=i!==j&&g.gq(g)===1?8:9
break
case 8:q=10
return c.b=new A.S(g.gT(g),g.gT(g)),1
case 10:case 9:f=r?new A.aO(h):new A.aL(h)
q=h!==j&&f.gq(f)===1?11:12
break
case 11:q=13
return c.b=new A.S(f.gT(f),f.gT(f)),1
case 13:case 12:case 6:++l
q=5
break
case 7:q=2
break
case 3:return 0
case 1:return c.c=o.at(-1),3}}}},
jo:function jo(){},
jn:function jn(){},
bs(a,b,c){var s=b==null?A.pf():b,r=A.al(a,c.h("l<0>"))
r.$flags=1
return new A.dj(s,r,c.h("dj<0>"))},
dj:function dj(a,b,c){this.b=a
this.a=b
this.$ti=c},
a7:function a7(){},
n9(a,b,c,d,e){return A.ca(a,new A.hP(b,c,d,e),!1,c.h("@<0>").l(d).h("+(1,2)"),e)},
e2:function e2(a,b,c){this.a=a
this.b=b
this.$ti=c},
hP:function hP(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
aT(a,b,c,d,e,f){return new A.e3(a,b,c,d.h("@<0>").l(e).l(f).h("e3<1,2,3>"))},
ce(a,b,c,d,e,f){return A.ca(a,new A.hQ(b,c,d,e,f),!1,c.h("@<0>").l(d).l(e).h("+(1,2,3)"),f)},
e3:function e3(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.$ti=d},
hQ:function hQ(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e},
jq(a,b,c,d,e,f,g,h){return new A.e4(a,b,c,d,e.h("@<0>").l(f).l(g).l(h).h("e4<1,2,3,4>"))},
hR(a,b,c,d,e,f,g){return A.ca(a,new A.hS(b,c,d,e,f,g),!1,c.h("@<0>").l(d).l(e).l(f).h("+(1,2,3,4)"),g)},
e4:function e4(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.$ti=e},
hS:function hS(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
lL(a,b,c,d,e,f,g,h,i,j){return new A.e5(a,b,c,d,e,f.h("@<0>").l(g).l(h).l(i).l(j).h("e5<1,2,3,4,5>"))},
kz(a,b,c,d,e,f,g,h){return A.ca(a,new A.hT(b,c,d,e,f,g,h),!1,c.h("@<0>").l(d).l(e).l(f).l(g).h("+(1,2,3,4,5)"),h)},
e5:function e5(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.$ti=f},
hT:function hT(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g},
na(a,b,c,d,e,f,g,h,i,j,k){return A.ca(a,new A.hU(b,c,d,e,f,g,h,i,j,k),!1,c.h("@<0>").l(d).l(e).l(f).l(g).l(h).l(i).l(j).h("+(1,2,3,4,5,6,7,8)"),k)},
e6:function e6(a,b,c,d,e,f,g,h,i){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.$ti=i},
hU:function hU(a,b,c,d,e,f,g,h,i,j){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j},
c9:function c9(){},
b2:function b2(a,b,c){this.b=a
this.a=b
this.$ti=c},
kD(a,b,c,d){var s=c==null?new A.bQ(null,t.cC):c,r=b==null?new A.bQ(null,t.cC):b
return new A.ea(s,r,a,d.h("ea<0>"))},
ea:function ea(a,b,c,d){var _=this
_.b=a
_.c=b
_.a=c
_.$ti=d},
f4:function f4(a){this.a=a},
bQ:function bQ(a,b){this.a=a
this.$ti=b},
aK(a,b,c){var s
switch(c){case!1:s=a instanceof A.bv&&a.a?new A.eQ(a,b):new A.cV(a,b)
break
case!0:s=a instanceof A.bv&&a.a?new A.eR(a,b):new A.em(a,b)
break
default:s=null}return s},
eW:function eW(){},
cV:function cV(a,b){this.a=a
this.b=b},
eQ:function eQ(a,b){this.a=a
this.b=b},
fE:function fE(a,b){this.a=a
this.b=b},
em:function em(a,b){this.a=a
this.b=b},
eR:function eR(a,b){this.a=a
this.b=b},
kA(a,b,c,d){if(a instanceof A.cV)return new A.fv(a.a,d,b,c)
else return new A.bS(d,A.jG(a,b,c,t.N))},
fv:function fv(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
aw:function aw(a,b,c,d,e){var _=this
_.e=a
_.b=b
_.c=c
_.a=d
_.$ti=e},
dz:function dz(){},
jG(a,b,c,d){return new A.dV(b,c,a,d.h("dV<0>"))},
dV:function dV(a,b,c,d){var _=this
_.b=a
_.c=b
_.a=c
_.$ti=d},
cf:function cf(){},
dR:function dR(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=0
_.r=!1
_.w=$
_.$ti=f},
i6:function i6(){},
bn:function bn(a,b){this.a=a
this.b=b},
i5:function i5(a,b,c){var _=this
_.a=a
_.b=!1
_.c=b
_.d=$
_.z=_.y=_.x=_.w=_.r=_.f=_.e=0
_.Q=!1
_.as=c},
hz:function hz(a,b,c,d,e,f,g,h,i,j){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j},
hA:function hA(a){this.a=a},
cd(a,b,c){return new A.y(A.lt(a.a,b.a,c),A.lt(a.b,b.b,c))},
dU(a,b){var s=a.a-b.a,r=a.b-b.b
return Math.sqrt(s*s+r*r)},
y:function y(a,b){this.a=a
this.b=b},
ay:function ay(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
f5:function f5(a,b){this.a=a
this.b=b},
f3:function f3(a,b,c){this.a=a
this.b=b
this.c=c},
br(a,b,c,d,e,f,g){return new A.au(a,b,c,d,e,f,g==null?a:g)},
oX(a9,b0){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4=b0.a,a5=b0.b,a6=b0.c-a4,a7=b0.d-a5,a8=a9.length
if(0>=a8)return A.b(a9,0)
s=a9[0]
r=s*a6
if(4>=a8)return A.b(a9,4)
q=a9[4]
p=q*a7
if(12>=a8)return A.b(a9,12)
o=s*a4+q*a5+a9[12]
q=a9[1]
n=q*a6
s=a9[5]
m=s*a7
if(13>=a8)return A.b(a9,13)
l=q*a4+s*a5+a9[13]
s=a9[3]
q=!1
if(s===0)if(a9[7]===0){if(15>=a8)return A.b(a9,15)
q=a9[15]===1}if(q){k=o+r
if(r<0)j=o
else{j=k
k=o}if(p<0)k+=p
else j+=p
i=l+n
if(n<0)h=l
else{h=i
i=l}if(m<0)i+=m
else h+=m
return new A.ay(k,i,j,h)}else{q=a9[7]
g=q*a7
if(15>=a8)return A.b(a9,15)
f=s*a4+q*a5+a9[15]
e=o/f
d=l/f
q=o+r
s=f+s*a6
c=q/s
a8=l+n
b=a8/s
a=f+g
a0=(o+p)/a
a1=(l+m)/a
s+=g
a2=(q+p)/s
a3=(a8+m)/s
return new A.ay(A.le(e,c,a0,a2),A.le(d,b,a1,a3),A.ld(e,c,a0,a2),A.ld(d,b,a1,a3))}},
le(a,b,c,d){var s=a<b?a:b,r=c<d?c:d
return s<r?s:r},
ld(a,b,c,d){var s=a>b?a:b,r=c>d?c:d
return s>r?s:r},
au:function au(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g},
ki(a,b,c,d,e){var s=A.cd(a,b,e),r=A.cd(b,c,e),q=A.cd(c,d,e),p=A.cd(s,r,e),o=A.cd(r,q,e)
return A.h([a,s,p,A.cd(p,o,e),o,q,d],t.mg)},
fp(a,b){var s=A.h([],t.v)
B.a.m(s,a)
return new A.ac(s,b)},
lB(a,b){var s,r,q,p,o,n
if(a==="")return A.fp(B.dw,b==null?B.m:b)
s=new A.i1(a,B.t,a.length)
s.aW()
r=A.h([],t.v)
q=new A.am(r,b==null?B.m:b)
p=new A.i0(B.v,B.v,B.v,B.t)
for(r=s.df(),o=r.$ti,r=new A.ar(r.a(),o.h("ar<1>")),o=o.c;r.p();){n=r.b
p.fK(n==null?o.a(n):n,q)}return q.aE()},
fq:function fq(a,b){this.a=a
this.b=b},
cP:function cP(a,b){this.a=a
this.b=b},
bA:function bA(){},
ab:function ab(a,b,c){this.b=a
this.c=b
this.a=c},
ax:function ax(a,b,c){this.b=a
this.c=b
this.a=c},
a6:function a6(a,b,c,d,e,f,g){var _=this
_.b=a
_.c=b
_.d=c
_.e=d
_.f=e
_.r=f
_.a=g},
hx:function hx(){},
cB:function cB(a){this.a=a},
am:function am(a,b){this.a=a
this.b=b},
ac:function ac(a,b){this.a=a
this.b=b},
iw:function iw(a){this.a=a
this.b=0},
iC:function iC(a,b,c,d){var _=this
_.a=a
_.b=$
_.c=b
_.d=c
_.e=$
_.f=d},
dS:function dS(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e},
mN(a){var s,r,q,p=a.length
if(p===0)throw A.f(A.eS("bytes was empty"))
s=a.byteLength
r=!1
if(s>20){if(0>=p)return A.b(a,0)
if(a[0]===137){if(1>=p)return A.b(a,1)
if(a[1]===80){if(2>=p)return A.b(a,2)
if(a[2]===78){if(3>=p)return A.b(a,3)
if(a[3]===71){if(4>=p)return A.b(a,4)
if(a[4]===13){if(5>=p)return A.b(a,5)
if(a[5]===10){if(6>=p)return A.b(a,6)
if(a[6]===26){if(7>=p)return A.b(a,7)
r=a[7]===10}}}}}}}}if(r){p=J.de(B.l.gJ(a))
return new A.hO(p.getUint32(16,!1),p.getUint32(20,!1))}r=!1
if(s>8){if(0>=p)return A.b(a,0)
if(a[0]===71){if(1>=p)return A.b(a,1)
if(a[1]===73){if(2>=p)return A.b(a,2)
if(a[2]===70){if(3>=p)return A.b(a,3)
if(a[3]===56){if(4>=p)return A.b(a,4)
q=a[4]
if(q===55||q===57){if(5>=p)return A.b(a,5)
r=a[5]===97}}}}}}if(r){p=J.de(B.l.gJ(a))
return new A.hD(p.getUint16(6,!0),p.getUint16(8,!0))}r=!1
if(s>12){if(0>=p)return A.b(a,0)
if(a[0]===255){if(1>=p)return A.b(a,1)
if(a[1]===216){if(2>=p)return A.b(a,2)
r=a[2]===255}}}if(r)return A.mX(J.de(B.l.gJ(a)))
r=!1
if(s>28){if(0>=p)return A.b(a,0)
if(a[0]===82){if(1>=p)return A.b(a,1)
if(a[1]===73){if(2>=p)return A.b(a,2)
if(a[2]===70){if(3>=p)return A.b(a,3)
if(a[3]===70){if(8>=p)return A.b(a,8)
if(a[8]===87){if(9>=p)return A.b(a,9)
if(a[9]===69){if(10>=p)return A.b(a,10)
if(a[10]===66){if(11>=p)return A.b(a,11)
r=a[11]===80}}}}}}}}if(r){p=J.de(B.l.gJ(a))
return new A.i7(p.getUint16(26,!0),p.getUint16(28,!0))}r=!1
if(s>22){if(0>=p)return A.b(a,0)
if(a[0]===66){if(1>=p)return A.b(a,1)
p=a[1]===77}else p=r}else p=r
if(p){p=J.de(B.l.gJ(a))
return new A.hv(p.getInt32(18,!0),p.getInt32(22,!0))}throw A.f(A.eS("unknown image type"))},
mX(a){var s,r=4+a.getUint16(4,!1)
while(r<a.byteLength){if(a.getUint8(r)!==255)throw A.f(A.K("Invalid JPEG file"))
if(B.a.I(B.du,a.getUint8(r+1))){s=a.getUint16(r+5,!1)
return new A.hH(a.getUint16(r+7,!1),s)}r+=2
r+=a.getUint16(r,!1)}throw A.f(A.K("Invalid JPEG"))},
bU:function bU(a,b){this.a=a
this.b=b},
hE:function hE(){},
hO:function hO(a,b){this.b=a
this.c=b},
hD:function hD(a,b){this.b=a
this.c=b},
hH:function hH(a,b){this.b=a
this.c=b},
i7:function i7(a,b){this.b=a
this.c=b},
hv:function hv(a,b){this.b=a
this.c=b},
dl(a,b,c,d){return new A.d(((B.f.ag(d*255,1)&255)<<24|(a&255)<<16|(b&255)<<8|c&255)>>>0)},
eZ(a,b,c,d){return new A.d(((a&255)<<24|(b&255)<<16|(c&255)<<8|d&255)>>>0)},
d:function d(a){this.a=a},
aZ:function aZ(){},
bg:function bg(a,b,c,d,e,f,g,h){var _=this
_.r=a
_.w=b
_.a=c
_.b=d
_.c=e
_.d=f
_.e=g
_.f=h},
dt:function dt(a,b){this.a=a
this.b=b},
bi:function bi(a,b,c,d,e,f,g,h,i){var _=this
_.r=a
_.w=b
_.x=c
_.a=d
_.b=e
_.c=f
_.d=g
_.e=h
_.f=i},
aF:function aF(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e},
cW:function cW(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
bR:function bR(a,b){this.a=a
this.b=b},
a5:function a5(a,b){this.a=a
this.b=b},
fn:function fn(a,b){this.a=a
this.b=b},
ed:function ed(a,b){this.a=a
this.b=b},
ee:function ee(a,b){this.a=a
this.b=b},
ek:function ek(a,b){this.a=a
this.b=b},
ej:function ej(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
ei:function ei(a,b,c,d,e,f,g,h){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h},
aX:function aX(a,b){this.a=a
this.b=b},
ck:function ck(a,b){this.a=a
this.b=b},
cj:function cj(a){this.a=a},
fg:function fg(a,b){this.a=a
this.b=b},
jP(a,b,c,d,e){var s=b==null?A.h([],t._):b
return new A.fR(e,c,s,a,d)},
b3(a,b,c){var s=b==null?A.h([],t._):b
return new A.bz(s,a,c==null?a.r:c)},
kG(a,b){var s=A.h([],t._)
return new A.fI(b,s,a,a.r)},
jK(a,b,c){return new A.fC(c,b,a,B.h)},
kv(a,b){return new A.cQ(a,b,b.r)},
kj(a,b,c){return new A.cF(b,c,a,a.r)},
kF(a,b){return new A.fH(a,b,b.r)},
kl(a,b,c){return new A.f6(a,b,c,c.r)},
C:function C(){},
h3:function h3(){},
fJ:function fJ(){},
af:function af(){},
fR:function fR(a,b,c,d,e){var _=this
_.r=a
_.w=b
_.d=c
_.b=d
_.a=e},
bz:function bz(a,b,c){this.d=a
this.b=b
this.a=c},
fI:function fI(a,b,c,d){var _=this
_.r=a
_.d=b
_.b=c
_.a=d},
fC:function fC(a,b,c,d){var _=this
_.r=a
_.d=b
_.b=c
_.a=d},
dk:function dk(a,b,c,d){var _=this
_.b=a
_.c=b
_.d=c
_.a=d},
dF:function dF(a,b,c,d,e){var _=this
_.b=a
_.c=b
_.d=c
_.e=d
_.a=e},
cQ:function cQ(a,b,c){this.d=a
this.b=b
this.a=c},
cF:function cF(a,b,c,d){var _=this
_.d=a
_.e=b
_.b=c
_.a=d},
fH:function fH(a,b,c){this.d=a
this.b=b
this.a=c},
f6:function f6(a,b,c,d){var _=this
_.d=a
_.e=b
_.b=c
_.a=d},
dT:function dT(a,b,c,d){var _=this
_.b=a
_.c=b
_.d=c
_.a=d},
nt(a,b){var s,r,q=a.cB()
if(a.Q!=null){s=a.r
s.b5(s.$ti.c.a(new A.d4("svg",A.jP(a.as,null,q.b,q.c,q.a))))
return}s=A.jP(a.as,null,q.b,q.c,q.a)
a.Q=s
r=a.at
r.toString
a.aN(r,s)
return},
no(a,b){var s,r,q,p,o=a.at
o=o==null?null:o.r
if(o===!0)return
o=a.r.gM(0)
s=a.as
r=A.b3(s,null,null)
q=a.f
p=q.gar()
o.b.aX(r,s.y,q.gaF(),a.P("mask"),p,q.b2(a),p)
p=a.at
p.toString
a.aN(p,r)
return},
nv(a,b){var s,r,q,p,o=a.at
o=o==null?null:o.r
if(o===!0)return
o=a.r.gM(0)
s=a.at
r=A.kG(a.as,s.gda()==="text")
q=a.f
p=q.gar()
o.b.aX(r,a.as.y,q.gaF(),a.P("mask"),p,q.b2(a),p)
a.aN(s,r)
return},
nu(a,b){var s=A.b3(a.as,null,null),r=a.at
r.toString
a.aN(r,s)
return},
nn(b1,b2){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8=null,a9="SourceGraphic",b0=b1.at
b0=b0==null?a8:b0.r
if(b0===!0)return
b0=b1.as
s=t.N
r=A.D(s,t.cp)
for(q=b1.aV(),p=q.$ti,q=new A.ar(q.a(),p.h("ar<1>")),p=p.c,o=t.s,n=a8,m=n,l=m,k=0,j=!1;q.p();){i=q.b
if(i==null)i=p.a(i)
if(i instanceof A.T){if(i.f$==null)i.an()
i=i.f$
i.toString
if(i==="feMerge")if(n!=null&&m!=null){r.C(0,n,new A.cn("merge","",m,0,0,0,0))
m=a8
l=n
n=m}continue}if(i instanceof A.L){if(i.f$==null)i.an()
h=i.f$
h.toString
g=h==="feGaussianBlur"
if(g||h==="feOffset"||h==="feMerge"){f=b1.as.a.j(0,"result")
e=f==null?a8:f
if(e==null){d=k+1
e="implicit_result_"+k
k=d}c=l==null?a9:l
f=b1.as.a.j(0,"in")
b=f==null?a8:f
if(b==null)b=c
if(g){a=b1.as.a.j(0,"stdDeviation")
if(a==null)a=a8
a0=0
a1=0
if(a!=null){i=B.c.aI(B.c.K(a),$.ml())
h=A.U(i)
g=h.h("bF<1>")
a2=A.al(new A.bF(i,h.h("ai(1)").a(new A.ix()),g),g.h("k.E"))
if(a2.length!==0){a0=A.aa(B.a.gT(a2),!0)
a1=a2.length>1?A.aa(a2[1],!0):a0}}if(a0!=null&&a0>=0&&a1!=null&&a1>=0){r.C(0,e,new A.cn("blur",b,B.y,a0,a1,0,0))
l=e}}else if(h==="feOffset"){a3=b1.as.a.j(0,"dx")
if(a3==null)a3=a8
a4=b1.as.a.j(0,"dy")
if(a4==null)a4=a8
if(a3!=null){i=A.aa(a3,!0)
a5=i==null?0:i}else a5=0
if(a4!=null){i=A.aa(a4,!0)
a6=i==null?0:i}else a6=0
r.C(0,e,new A.cn("offset",b,B.y,0,0,a5,a6))
l=e}else if(h==="feMerge")if(i.r){r.C(0,e,new A.cn("merge","",B.y,0,0,0,0))
l=e}else{m=A.h([],o)
n=e}}else if(h==="feMergeNode"){i=b1.as.a.j(0,"in")
if(i==null)i=a8
b=i==null?l:i
if(b==null)b=a9
if(m!=null)B.a.i(m,b)}else{if(!i.r)b1.bu()
j=!0}}}if(j)return
if(l==null)return
a7=new A.iy(A.by(s),r).$1(l)
if(a7==null||J.aC(a7)===0)return
s=J.bb(a7)
q=!1
if(s.gq(a7)===1)if(!s.gT(a7).a){s=s.gT(a7)
s=!(s.b>0||s.c>0||s.d!==0||s.e!==0)}else s=q
else s=q
if(s)return
b1.f.d.C(0,"url(#"+A.i(b0.b)+")",new A.ch(a7))
return},
nr(a,b){var s,r,q,p,o,n,m,l,k,j=null,i=a.at
i=i==null?j:i.r
if(i===!0)return
s=a.as
r=a.P("width")
if(r==null)r=""
q=a.P("height")
if(q==null)q=""
p=A.ly(r,"width",a.Q)
o=A.ly(q,"height",a.Q)
if(p==null||o==null){n=a.cB()
p=n.a
o=n.b}i=s.a
m=i.j(0,"x")
l=i.j(0,"y")
a.z.i(0,"url(#"+A.i(a.as.b)+")")
k=A.b3(A.jL(s.z,s.y,s.x,s.d,j,j,s.f,s.w,j,s.Q,s.at,s.as,o,s.c,s.b,j,j,i,s.e,j,j,j,j,s.r,p,A.dp(m),A.dp(l)),j,j)
i=a.at
i.toString
a.aN(i,k)
return},
nw(a,b){var s,r,q,p,o,n,m=a.r.gM(0),l=a.as.c
if(l==null||l.length===0)return
s=A.hr(a.P("transform"))
if(s==null)s=B.h
r=a.H("x","0")
q=a.Q
q=q==null?null:q.r
p=a.a
q=A.a0(r,q,p,!1)
q.toString
r=a.H("y","0")
o=a.Q
r=A.a0(r,o==null?null:o.w,p,!1)
r.toString
n=A.b3(B.k,null,s.ak(q,r))
r=a.f
q=r.gar()
s=r.gaF()
n.bF(A.kj(a.as,"url("+l+")",q),s,q,q)
if("#"+A.i(a.as.b)!==l)a.bh(n)
m.b.aX(n,a.as.y,s,a.P("mask"),q,r.b2(a),q)
return},
kJ(a,b,c){var s,r,q,p,o,n,m,l="stop-color"
for(s=a.aV(),r=s.$ti,s=new A.ar(s.a(),r.h("ar<1>")),r=r.c;s.p();){q=s.b
if(q==null)q=r.a(q)
if(q instanceof A.T)continue
if(q instanceof A.L){p=a.as.a.j(0,"stop-opacity")
if(p==null)p="1"
q=a.as.a.j(0,l)
if(q==null)q=null
o=a.b1(q,l,a.as.b)
if(o==null)o=B.p
q=A.aa(p,!1)
q.toString
n=o.a
B.a.i(b,A.dl(n>>>16&255,n>>>8&255,n&255,q))
m=a.as.a.j(0,"offset")
B.a.i(c,A.bM(m==null?"0%":m))}}return},
ns(a,b){var s,r,q,p,o,n,m,l,k=a.de(),j=a.H("cx","50%"),i=a.H("cy","50%"),h=a.H("r","50%"),g=a.H("fx",j),f=a.H("fy",i),e=a.dg(),d=a.as,c=A.hr(a.P("gradientTransform"))
if(!a.at.r){s=A.h([],t.n)
r=A.h([],t.W)
A.kJ(a,r,s)}else{s=null
r=null}j.toString
q=A.bM(j)
i.toString
p=A.bM(i)
h.toString
o=A.bM(h)
g.toString
n=A.bM(g)
f.toString
m=A.bM(f)
l=n!==q||m!==p?new A.y(n,m):null
a.f.cQ(new A.bi(new A.y(q,p),o,l,"url(#"+A.i(d.b)+")",r,s,e,k,c),a.as.c)
return},
nq(a,b){var s,r,q,p,o,n,m,l,k=a.de(),j=a.H("x1","0%")
j.toString
s=a.H("x2","100%")
s.toString
r=a.H("y1","0%")
r.toString
q=a.H("y2","0%")
q.toString
p=a.as
o=A.hr(a.P("gradientTransform"))
n=a.dg()
if(!a.at.r){m=A.h([],t.n)
l=A.h([],t.W)
A.kJ(a,l,m)}else{m=null
l=null}a.f.cQ(new A.bg(new A.y(A.bM(j),A.bM(r)),new A.y(A.bM(s),A.bM(q)),"url(#"+A.i(p.b)+")",l,m,n,k,o),a.as.c)
return},
nm(a,b){var s,r,q,p,o,n,m,l,k,j,i=a.as,h=A.h([],t._)
for(s=a.aV(),r=s.$ti,s=new A.ar(s.a(),r.h("ar<1>")),r=r.c,q=a.f,p=q.gar(),o=t.v,n=a.r;s.p();){m=s.b
if(m==null)m=r.a(m)
if(m instanceof A.T)continue
if(m instanceof A.L){m=m.e
l=B.al.j(0,m)
if(l!=null){m=l.$1(a)
m.toString
k=n.gM(0)
m=a.eW(m,k.b.a).a
m=A.h(m.slice(0),A.U(m))
k=a.as.x
if(k==null)k=B.m
j=A.h([],o)
B.a.m(j,m)
m=a.as
B.a.i(h,new A.cQ(new A.ac(j,k),m,m.r))}else if(m==="use"){m=a.as
B.a.i(h,new A.cF("url("+A.i(m.c)+")",p,m,m.r))}}}q.eN("url(#"+A.i(i.b)+")",h)
return},
np(a,b){var s,r,q,p,o,n,m,l=a.as.c
if(l==null)return
if(B.c.a3(l,"data:")){s=B.c.aq(l,";")+1
r=B.c.Z(l,",",s)
q=B.c.G(l,B.c.aq(l,"/")+1,s-1)
p=$.jt()
o=A.dd(q,p,"").toLowerCase()
n=B.dJ.j(0,o)
if(n==null){A.lI("Warning: Unsupported image format "+o)
return}r=B.c.X(l,r+1)
m=A.kl(B.a3.ap(A.dd(r,p,"")),n,a.as)
r=a.f
q=r.gar()
a.r.gM(0).b.bF(m,r.gaF(),q,q)
a.bh(m)
return}return},
nG(a){var s,r,q,p,o=a.Q,n=o==null,m=n?null:o.r,l=n?null:o.w
o=a.a
n=A.a0(a.H("cx","0"),m,o,!1)
n.toString
s=A.a0(a.H("cy","0"),l,o,!1)
s.toString
r=m!=null&&l!=null?Math.sqrt(m*m+l*l)/Math.sqrt(2):null
o=A.a0(a.H("r","0"),r,o,!1)
o.toString
q=a.as.w
p=A.h([],t.v)
return new A.am(p,q==null?B.m:q).cR(new A.ay(n-o,s-o,n+o,s+o)).aE()},
nJ(a){var s=a.H("d","")
s.toString
return A.lB(s,a.as.w)},
nM(a){var s,r,q,p,o,n,m,l,k=a.Q,j=k==null,i=j?null:k.r,h=j?null:k.w
k=a.a
j=A.a0(a.H("x","0"),i,k,!1)
j.toString
s=A.a0(a.H("y","0"),h,k,!1)
s.toString
r=A.a0(a.H("width","0"),i,k,!1)
r.toString
q=A.a0(a.H("height","0"),h,k,!1)
q.toString
p=a.P("rx")
o=a.P("ry")
if(p==null)p=o
if(o==null)o=p
if(p!=null&&p!==""){n=A.a0(p,i,k,!1)
n.toString
k=A.a0(o,h,k,!1)
k.toString
m=a.as.w
l=A.h([],t.v)
return new A.am(l,m==null?B.m:m).eS(new A.ay(j,s,j+r,s+q),n,k).aE()}k=a.as.w
n=A.h([],t.v)
return new A.am(n,k==null?B.m:k).cS(new A.ay(j,s,j+r,s+q)).aE()},
nK(a){return A.kO(a,!0)},
nL(a){return A.kO(a,!1)},
kO(a,b){var s,r=a.H("points","")
r.toString
if(r==="")return null
s=b?"z":""
return A.lB("M"+r+s,a.as.w)},
nH(a){var s,r,q,p,o=a.Q,n=o==null,m=n?null:o.r,l=n?null:o.w
o=a.a
n=A.a0(a.H("cx","0"),m,o,!1)
n.toString
s=A.a0(a.H("cy","0"),l,o,!1)
s.toString
r=A.a0(a.H("rx","0"),m,o,!1)
r.toString
o=A.a0(a.H("ry","0"),l,o,!1)
o.toString
n-=r
s-=o
q=a.as.w
p=A.h([],t.v)
return new A.am(p,q==null?B.m:q).cR(new A.ay(n,s,n+r*2,s+o*2)).aE()},
nI(a){var s,r,q,p,o=a.Q,n=o==null,m=n?null:o.r,l=n?null:o.w
o=a.a
n=A.a0(a.H("x1","0"),m,o,!1)
n.toString
s=A.a0(a.H("x2","0"),m,o,!1)
s.toString
r=A.a0(a.H("y1","0"),l,o,!1)
r.toString
o=A.a0(a.H("y2","0"),l,o,!1)
o.toString
q=a.as.w
p=A.h([],t.v)
if(q==null)q=B.m
B.a.i(p,new A.ax(n,r,B.q))
B.a.i(p,new A.ab(s,o,B.j))
return new A.am(p,q).aE()},
jL(a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,a0,a1,a2,a3,a4,a5,a6,a7){return new A.ef(r,o,n,d,s,g,a4,h,c,b,a,j,l,k,a1,a3,a2,a5,m,a6,a0,a7,e,f,p,q,i)},
dp(a){var s,r
if(a==null||a==="")return null
if(A.lr(a))return new A.cG(A.lz(a,1),B.f7)
if(A.pp(a)){s=B.c.K(a)
return new A.cG(A.bq(B.c.G(s,0,s.length-2)),B.f8)}r=A.aa(a,!1)
r.toString
return new A.cG(r,B.f6)},
ix:function ix(){},
iy:function iy(a,b){this.a=a
this.b=b},
d4:function d4(a,b){this.a=a
this.b=b},
b6:function b6(a,b,c,d,e,f,g,h){var _=this
_.a=a
_.b=b
_.c=c
_.e=d
_.f=e
_.r=f
_.y=_.x=_.w=!0
_.z=g
_.Q=null
_.as=h
_.at=null
_.ax=0
_.ay=null
_.ch=!1},
h7:function h7(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=0
_.r=e},
iI:function iI(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
iH:function iH(){},
iF:function iF(){},
iE:function iE(a){this.a=a},
iG:function iG(a){this.a=a},
hc:function hc(a,b,c){this.a=a
this.b=b
this.c=c},
ef:function ef(a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,a0,a1,a2,a3,a4,a5,a6,a7){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j
_.z=k
_.Q=l
_.as=m
_.at=n
_.ax=o
_.ay=p
_.ch=q
_.CW=r
_.cx=s
_.cy=a0
_.db=a1
_.dx=a2
_.dy=a3
_.fr=a4
_.fx=a5
_.fy=a6
_.go=a7},
hZ:function hZ(){},
eu:function eu(a,b){this.a=a
this.b=b},
cG:function cG(a,b){this.a=a
this.b=b},
eg:function eg(a,b,c,d,e,f,g,h,i,j,k){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j
_.z=k},
cX:function cX(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e},
bt:function bt(a,b){this.a=a
this.b=b},
cn:function cn(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g},
fz:function fz(a,b,c,d,e){var _=this
_.a=a
_.b=$
_.c=null
_.d=b
_.e=c
_.f=d
_.r=e
_.w=0
_.x=null},
hW:function hW(){},
cU:function cU(a,b){this.a=a
this.b=b},
e_:function e_(a,b){this.a=a
this.b=b},
cT:function cT(a,b,c){this.a=a
this.b=b
this.c=c},
fw:function fw(a,b){this.a=a
this.b=b},
fx:function fx(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
dZ:function dZ(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
fy:function fy(a,b,c,d,e,f,g,h){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h},
az:function az(a,b,c,d,e){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e},
ch:function ch(a){this.a=a},
eh:function eh(a,b,c){this.a=a
this.b=b
this.c=c},
P:function P(){},
aM:function aM(){},
f_:function f_(a){var _=this
_.a=a
_.c=_.b=$
_.d=null},
hw:function hw(a,b){this.a=a
this.b=b},
h2:function h2(){},
fQ:function fQ(a,b,c,d,e,f,g,h,i,j,k){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j
_.z=k},
aW:function aW(a,b){this.a=a
this.b=b},
av:function av(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
fh:function fh(a){this.a=a},
fP:function fP(a){this.a=a},
ae:function ae(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
oV(a){var s=a.aG(0)
s.toString
switch(s){case"<":return"&lt;"
case"&":return"&amp;"
case"]]>":return"]]&gt;"
default:return A.jT(s)}},
oR(a){var s=a.aG(0)
s.toString
switch(s){case"'":return"&apos;"
case"&":return"&amp;"
case"<":return"&lt;"
default:return A.jT(s)}},
od(a){var s=a.aG(0)
s.toString
switch(s){case'"':return"&quot;"
case"&":return"&amp;"
case"<":return"&lt;"
default:return A.jT(s)}},
jT(a){var s=t.mO
return A.kt(new A.aO(a),s.h("a(k.E)").a(new A.iV()),s.h("k.E"),t.N).bT(0)},
fV:function fV(){},
iV:function iV(){},
ol(a,b){var s,r,q
for(s=a.length,r=b;r<s;++r){if(!(r>=0))return A.b(a,r)
q=a.charCodeAt(r)
if(q===59)return r
if(q===38)return-1}return-1},
bZ:function bZ(){},
N:function N(a,b,c){this.c=a
this.a=b
this.b=c},
bG:function bG(a,b){this.a=a
this.b=b},
fY:function fY(){},
is:function is(){},
ni(a,b,c){return new A.h0(b,c,$,$,$,a)},
h0:function h0(a,b,c,d,e,f){var _=this
_.b=a
_.c=b
_.w$=c
_.x$=d
_.y$=e
_.a=f},
hl:function hl(){},
fU:function fU(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.$ti=d},
cZ:function cZ(a,b){this.a=a
this.b=b},
h_:function h_(a){this.a=a},
iW:function iW(){},
fT:function fT(a,b,c,d,e,f,g,h,i,j){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j
_.as=_.Q=_.z=!1},
it:function it(){},
iu:function iu(){},
ep:function ep(){},
fZ:function fZ(){},
hh:function hh(a,b){this.a=a
this.b=b},
hn:function hn(){},
J:function J(){},
hi:function hi(){},
hj:function hj(){},
hk:function hk(){},
aH:function aH(a,b,c,d,e){var _=this
_.e=a
_.d$=b
_.b$=c
_.c$=d
_.a$=e},
b7:function b7(a,b,c,d,e){var _=this
_.e=a
_.d$=b
_.b$=c
_.c$=d
_.a$=e},
aP:function aP(a,b,c,d,e){var _=this
_.e=a
_.d$=b
_.b$=c
_.c$=d
_.a$=e},
b8:function b8(a,b,c,d,e,f,g){var _=this
_.e=a
_.f=b
_.r=c
_.d$=d
_.b$=e
_.c$=f
_.a$=g},
T:function T(a,b,c,d,e,f,g,h){var _=this
_.e=a
_.e$=b
_.f$=c
_.r$=d
_.d$=e
_.b$=f
_.c$=g
_.a$=h},
he:function he(){},
b9:function b9(a,b,c,d,e,f){var _=this
_.e=a
_.f=b
_.d$=c
_.b$=d
_.c$=e
_.a$=f},
L:function L(a,b,c,d,e,f,g,h,i,j){var _=this
_.e=a
_.f=b
_.r=c
_.e$=d
_.f$=e
_.r$=f
_.d$=g
_.b$=h
_.c$=i
_.a$=j},
hm:function hm(){},
bH:function bH(a,b,c,d,e,f){var _=this
_.e=a
_.f=b
_.r=$
_.d$=c
_.b$=d
_.c$=e
_.a$=f},
fW:function fW(a,b,c,d,e,f,g,h,i,j){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h
_.x=i
_.y=j},
i8:function i8(){},
fX:function fX(a){this.a=a},
ig:function ig(a){this.a=a},
ir:function ir(){},
id:function id(a){this.a=a},
i9:function i9(){},
ia:function ia(){},
ic:function ic(){},
ib:function ib(){},
io:function io(){},
ih:function ih(){},
ie:function ie(){},
ii:function ii(){},
ip:function ip(){},
iq:function iq(){},
im:function im(){},
ik:function ik(){},
ij:function ij(){},
il:function il(){},
ja:function ja(){},
dn:function dn(a,b){this.a=a
this.$ti=b},
a1:function a1(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.a$=d
_.e$=e
_.f$=f
_.r$=g},
hf:function hf(){},
hg:function hg(){},
eo:function eo(){},
lP(a){return v.mangledGlobalNames[a]},
pT(a){if(typeof dartPrint=="function"){dartPrint(a)
return}if(typeof console=="object"&&typeof console.log!="undefined"){console.log(a)
return}if(typeof print=="function"){print(a)
return}throw"Unable to print message: "+String(a)},
q1(a){throw A.a3(A.kq(a),new Error())},
a2(){throw A.a3(A.mY(""),new Error())},
hs(){throw A.a3(A.kq(""),new Error())},
o7(a,b,c){t.b.a(a)
if(A.ba(c)>=1)return a.$1(b)
return a.$0()},
p0(a,b,c){var s,r,q,p,o,n,m,l,k
try{t.c.a(a)
p=A.q3(B.eU.ap(a))
o=A.p_(p,b)
n=o.a
m=o.b
c.$1(new A.d1(m.a+a.length*2,m.b))
if(n!=null){o=A.p4(n,b)
if(!(o.a<=1e6&&o.b<=5e7))A.Q(B.eo)
p=n.c}l=A.oe(A.lw(p,null,!1,!1,!1,"Svg loader",b,!1),!1)
return l}catch(k){l=A.js(k)
if(l instanceof A.ap)throw k
else if(l instanceof A.dQ)throw k
else{s=l
r=A.pi(k)
q=A.i(s)
if(J.aC(q)>300)q=J.mB(q,0,300)+"..."
A.mM(new A.ap("The SVG cannot be parsed: "+A.i(q)),r)}}},
q3(a){var s,r,q=A.l8(a)
if(q==null)return a
s=A.og(a,q+1)
if(s==null)throw A.f(B.ek)
r=B.c.hc(a,q,s,"")
if(A.l8(r)!=null)throw A.f(B.ej)
return r},
l8(a){var s,r,q,p,o,n,m="<!DOCTYPE"
for(s=B.c.aq(a,m),r=a.length;s>=0;s=B.c.Z(a,m,q)){q=s+9
for(p=q;p<r;){if(!(p>=0))return A.b(a,p)
o=a.charCodeAt(p)
if(o===91)return p
if(o===60||o===62)break
n=o===34
if(n||o===39){n=n?'"':"'"
p=B.c.Z(a,n,p+1)
if(p<0)break}++p}}return null},
og(a,b){var s,r,q,p,o,n,m=null
for(s=a.length,r=!1;b<s;){if(!(b>=0))return A.b(a,b)
q=a.charCodeAt(b)
if(r){p=q===62
if(!p){o=q===34
if(o||q===39){o=o?'"':"'"
b=B.c.Z(a,o,b+1)
if(b<0)return m}}r=!p}else if(q===93)return b+1
else{r=!1
if(B.c.av(a,"<!--",b)){n=B.c.Z(a,"-->",b+4)
if(n<0)return m
b=n+2}else if(B.c.av(a,"<?",b)){n=B.c.Z(a,"?>",b+2)
if(n<0)return m
b=n+1}else r=B.c.av(a,"<!",b)}++b}return m},
ks(a,b){var s,r,q,p,o,n,m,l
A.jI(0,0,b<=0?0:Math.min(b,a.length),"start")
s=a.length
r=Math.min(b,s)
for(q=1,p=1,o=0,n=0;n<r;++n){if(!(n<s))return A.b(a,n)
m=1
switch(a.charCodeAt(n)){case 10:++q
o=n+1
p=m
break
case 13:l=n+1
if(l<s&&a.charCodeAt(l)===10){if(b===l)return new A.cs(p+b-o,q)
n=l}++q
o=n+1
p=m
break}}return new A.cs(p+b-o,q)},
pU(a,b){var s,r,q,p,o,n,m,l,k,j,i=A.D(t.ob,t.n4)
a=A.l4(a,i,b)
s=A.h([a],t.C)
r=new A.ex(t.im)
r.i(0,a)
q=A.h([],t.fW)
for(p=t.oH;o=s.length,o!==0;){if(0>=o)return A.b(s,-1)
n=s.pop()
for(o=n.gab(),m=o.length,l=0;l<o.length;o.length===m||(0,A.z)(o),++l){k=o[l]
if(k instanceof A.n){j=A.l4(k,i,p)
B.a.i(q,new A.d3(n,k,j))
k=j}if(r.i(0,k))B.a.i(s,k)}}for(p=q.length,l=0;l<q.length;q.length===p||(0,A.z)(q),++l){o=q[l]
o.a.a5(o.b,o.c)}return a},
l4(a,b,c){var s,r,q,p,o,n=b.j(0,a)
if(n!=null)return c.h("l<0>").a(n)
s=A.by(c.h("hV<0>"))
while(a instanceof A.n){r=b.j(0,a)
if(r!=null){c.h("l<0>").a(r)
a=r
break}else if(!s.i(0,a))throw A.f(A.K("Recursive references detected: "+s.k(0)))
q=a.c.$0()
a=q}for(q=A.nx(s,s.r,s.$ti.c),p=q.$ti.c;q.p();){o=q.d
b.C(0,o==null?p.a(o):o,a)}return a},
ll(a,b,c,d){var s=new A.aL(a),r=s.gaH(s),q=b?A.pv(a,!0,!1):new A.e8(r),p=A.lO(a,!1),o=b?" (case-insensitive)":""
c='"'+p+'"'+o+" expected"
return A.aK(q,c,!1)},
A(a){var s
switch(a.length){case 0:s=new A.bQ(a,t.pf)
break
case 1:s=A.ll(a,!1,null,!1)
break
default:s=new A.fE(a,'"'+a+'" expected')
break}return s},
pW(a,b){var s=t.L
s.a(a)
s.a(b)
return a},
pX(a,b){var s=t.L
s.a(a)
return s.a(b)},
pV(a,b){var s=t.L
s.a(a)
s.a(b)
return a.b<=b.b?b:a},
px(a){var s,r,q,p,o,n=$.m9().d7(a)
if(n==null)return null
s=n.W("commaRed")
if(s==null)s=n.W("spaceRed")
r=n.W("commaGreen")
if(r==null)r=n.W("spaceGreen")
q=n.W("commaBlue")
if(q==null)q=n.W("spaceBlue")
p=n.W("commaAlpha")
o=p==null?n.W("spaceAlpha"):p
if(o==null)o="1"
s.toString
r.toString
q.toString
return new A.eG([o,q,r,s])},
pw(a){var s,r,q,p,o,n=$.m8().d7(a)
if(n==null)return null
s=n.W("commaHue")
if(s==null)s=n.W("spaceHue")
r=n.W("commaSaturation")
if(r==null)r=n.W("spaceSaturation")
q=n.W("commaLightness")
if(q==null)q=n.W("spaceLightness")
p=n.W("commaHslAlpha")
o=p==null?n.W("spaceHslAlpha"):p
if(o==null)o="1"
s.toString
r.toString
q.toString
return new A.eH([o,s,q,r])},
jV(a,b,c){var s
a+=(1-b)*(0.5-a)
s=c*2
return B.f.aR(B.f.a8(c<0.5?s*a:s*(1-a)+2*a-1,0,1)*255)},
j2(a,b){var s
if(B.c.aB(a,"%"))return B.f.aR(B.f.a8(A.bq(B.c.G(a,0,a.length-1)),0,100)*2.55)
s=A.bq(a)
if(b)return B.f.aR(B.f.a8(s,0,1)*255)
return B.f.aR(B.f.a8(s,0,255))},
j3(a){return A.bq(B.c.aB(a,"%")?B.c.G(a,0,a.length-1):a)},
oG(a){if(B.c.aB(a,"%"))return B.f.aR(B.f.a8(A.j3(a),0,100)/100*255)
return B.f.aR(B.f.a8(A.bq(a),0,1)*255)},
aa(a,b){if(a==null)return null
a=B.c.K(B.c.aQ(B.c.aQ(B.c.aQ(B.c.aQ(B.c.aQ(B.c.aQ(a,"rem",""),"em",""),"ex",""),"px",""),"pt",""),"%",""))
if(b)return A.dW(a)
return A.bq(a)},
a0(a,b,c,d){var s,r,q=null,p=a==null,o=p?q:B.c.aB(B.c.K(a),"%")
if(o===!0){if(b==null||b==1/0||b==-1/0){if(d)return q
throw A.f(A.aY('Percentage value "'+A.i(a)+'" requires a reference dimension (viewport width/height) but none was available.',q,q))}s=A.aa(a,d)
return s!=null?s/100*b:q}o=p?q:B.c.I(a,"pt")
if(o===!0)r=1.3333333333333333
else{o=p?q:B.c.I(a,"rem")
if(o===!0)r=c.b
else{o=p?q:B.c.I(a,"em")
if(o===!0)r=c.b
else{p=p?q:B.c.I(a,"ex")
r=p===!0?c.c:1}}}s=A.aa(a,d)
return s!=null?s*r:q},
oN(a){var s,r,q,p,o,n,m,l=A.h([],t.n)
for(s=a.length,r="",q=0;q<s;++q){p=a[q]
o=p===" "||p==="-"||p===","
n=q>0&&a[q-1].toLowerCase()==="e"
if(o&&!n){if(r!==""){m=A.aa(r,!1)
m.toString
B.a.i(l,m)}r=p==="-"?"-":""}else{if(p===".")if(B.c.I(r,".")){m=A.aa(r,!1)
m.toString
B.a.i(l,m)
r=""}r+=p}}if(r.length!==0){s=A.aa(r,!1)
s.toString
B.a.i(l,s)}return l},
hr(a){var s,r,q,p,o,n,m,l,k
if(a==null||a==="")return null
s=$.mo()
if(!s.b.test(a))throw A.f(A.K("illegal or unsupported transform: "+a))
s=$.mn().bd(0,a)
s=A.al(s,A.x(s).h("k.E"))
r=A.U(s).h("aG<1>")
q=new A.aG(s,r)
for(s=new A.aE(q,q.gq(0),r.h("aE<X.E>")),r=r.h("X.E"),p=B.h;s.p();){o=s.d
if(o==null)o=r.a(o)
n=o.aG(1)
n.toString
m=B.c.K(n)
o=o.aG(2)
o.toString
l=A.oN(B.c.K(o))
k=B.dK.j(0,m)
if(k==null)throw A.f(A.K("Unsupported transform: "+m))
p=k.$2(l,p)}return p},
oH(a,b){var s,r,q,p,o,n
t.H.a(a)
s=a.length
if(0>=s)return A.b(a,0)
r=a[0]
if(1>=s)return A.b(a,1)
q=a[1]
if(2>=s)return A.b(a,2)
p=a[2]
if(3>=s)return A.b(a,3)
o=a[3]
if(4>=s)return A.b(a,4)
n=a[4]
if(5>=s)return A.b(a,5)
return A.br(r,q,p,o,n,a[5],1).a_(b)},
oK(a,b){return A.br(1,0,Math.tan(B.a.gT(t.H.a(a))),1,0,0,null).a_(b)},
oL(a,b){return A.br(1,Math.tan(B.a.gT(t.H.a(a))),0,1,0,0,null).a_(b)},
oM(a,b){var s
t.H.a(a)
s=a.length<2?0:a[1]
return A.br(1,0,0,1,B.a.gT(a),s,null).a_(b)},
oJ(a,b){var s,r
t.H.a(a)
s=a.length
if(0>=s)return A.b(a,0)
r=a[0]
return A.br(r,0,0,s<2?r:a[1],0,0,null).a_(b)},
oI(a,b){var s,r,q,p
t.H.a(a)
if(0>=a.length)return A.b(a,0)
s=B.h.hd(a[0]*3.141592653589793/180)
r=a.length
if(r>1){q=a[1]
if(r===3){if(2>=r)return A.b(a,2)
p=a[2]}else p=q
return A.br(1,0,0,1,q,p,null).a_(s).ak(-q,-p).a_(b)}else return s.a_(b)},
lA(a){if(a==="inherit"||a==null)return null
return a!=="evenodd"?B.m:B.dZ},
bM(a){var s
if(A.lr(a))return A.lz(a,1)
else{s=A.aa(a,!1)
s.toString
return s}},
lz(a,b){var s=A.aa(B.c.G(a,0,a.length-1),!1)
s.toString
return s/100*b},
lr(a){var s=B.c.aB(a,"%")
return s},
pp(a){var s=B.c.K(a)
return B.c.aB(s.toLowerCase(),"em")&&A.dW(B.c.G(s,0,s.length-2))!=null},
ly(a,b,c){var s,r,q
if(c!=null)if(b==="width")s=c.r
else s=b==="height"?c.w:null
else s=null
if(B.c.I(a,"%")){r=A.bq(B.c.G(a,0,a.length-1))
s.toString
q=r/100*s}else if(B.c.a3(a,"0.")){r=A.bq(a)
s.toString
q=r*s}else q=a.length!==0?A.bq(a):null
return q},
aA(a,b,c){var s,r
if(a==null)return b==null
if(b==null||a.length!==b.length)return!1
if(a===b)return!0
for(s=0;s<a.length;++s){r=a[s]
if(!(s<b.length))return A.b(b,s)
if(!J.a4(r,b[s]))return!1}return!0},
lt(a,b,c){return(1-c)*a+c*b},
lw(a,b,c,a0,a1,a2,a3,a4){var s,r,q,p,o,n,m,l,k,j,i="PathOps library was not initialized.",h=t.N,g=t.U,f=new A.h7(A.D(h,t.m8),A.D(h,g),A.D(h,t.j4),A.D(h,t.ac),A.D(h,t.mf)),e=A.hK(A.n0(10),null,!1,t.oy),d=new A.b6(a3,b,A.lx(a,!1).gE(0),!1,f,new A.dC(e,t.iw),A.by(h),B.k)
d.y=d.x=d.w=!1
d.es()
e=d.Q
e.toString
s=t.ar.a(new A.fz(f.gdP(),A.D(g,g),A.by(h),A.by(h),A.by(h))).bm(e,B.h)
if(d.w)A.Q(A.hC(i))
if(d.x)A.Q(A.hC(i))
if(d.y)A.Q(A.hC(i))
h=t.S
g=A.D(t.Z,h)
f=A.D(t.V,h)
e=A.D(t.x,h)
r=A.D(t.z,h)
q=A.D(t.q,h)
p=A.D(t.d6,h)
o=A.h([],t.bh)
n=A.D(t.l,h)
m=A.D(t.B,h)
l=new A.f_(new A.hz(g,f,e,r,q,p,o,A.D(t.K,h),n,m))
l.bm(s,null)
h=l.b
h===$&&A.a2()
k=l.c
k===$&&A.a2()
j=g.$ti.h("W<1>")
g=A.al(new A.W(g,j),j.h("k.E"))
j=f.$ti.h("W<1>")
f=A.al(new A.W(f,j),j.h("k.E"))
j=e.$ti.h("W<1>")
e=A.al(new A.W(e,j),j.h("k.E"))
j=p.$ti.h("W<1>")
p=A.al(new A.W(p,j),j.h("k.E"))
j=r.$ti.h("W<1>")
r=A.al(new A.W(r,j),j.h("k.E"))
j=q.$ti.h("W<1>")
q=A.al(new A.W(q,j),j.h("k.E"))
j=n.$ti.h("W<1>")
n=A.al(new A.W(n,j),j.h("k.E"))
j=m.$ti.h("W<1>")
m=A.al(new A.W(m,j),j.h("k.E"))
return new A.fQ(h,k,g,f,p,e,r,q,n,m,o)},
of(a){if(a==null||a.n(0,B.h))return null
return a.aD()},
l5(a,b,c,d){var s,r,q,p,o,n,m,l,k,j
if(a==null)return
if(a instanceof A.bg){s=a.r
r=a.w
q=A.h([],t.t)
for(p=a.b,o=p.length,n=0;n<p.length;p.length===o||(0,A.z)(p),++n)q.push(p[n].a)
q=new Int32Array(A.bL(q))
p=a.c
p.toString
p=new Float32Array(A.bL(p))
o=a.d.a
d.S(B.aB)
m=d.r++
B.a.i(d.a,39)
d.af(m)
d.a7(s.a)
d.a7(s.b)
d.a7(r.a)
d.a7(r.b)
d.af(q.length)
d.cD(q)
d.af(p.length)
d.cC(p)
B.a.i(d.a,o)}else if(a instanceof A.bi){s=a.r
r=a.w
q=a.x
p=q==null
o=p?null:q.a
q=p?null:q.b
p=A.h([],t.t)
for(l=a.b,k=l.length,n=0;n<l.length;l.length===k||(0,A.z)(l),++n)p.push(l[n].a)
p=new Int32Array(A.bL(p))
l=a.c
l.toString
l=new Float32Array(A.bL(l))
k=a.d.a
j=A.of(a.f)
d.S(B.aB)
m=d.r++
B.a.i(d.a,40)
d.af(m)
d.a7(s.a)
d.a7(s.b)
d.a7(r)
s=o!=null&&q!=null
r=d.a
if(s){B.a.i(r,1)
d.a7(o)
d.a7(q)}else B.a.i(r,0)
d.af(p.length)
d.cD(p)
d.af(l.length)
d.cC(l)
d.eM(j)
B.a.i(d.a,k)}else throw A.f(A.K("illegal shader type: "+a.k(0)))
b.C(0,a,m)},
oe(c5,c6){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,b0,b1,b2,b3,b4,b5,b6,b7,b8,b9=null,c0=65535,c1=t.t,c2=A.h([],c1),c3=new DataView(new ArrayBuffer(8)),c4=new A.i5(c2,c3,B.f2)
c4.d=J.ka(B.ao.gJ(c3))
c4.eu(8924514)
B.a.i(c4.a,1)
if(c4.as.a!==0)A.Q(A.K("Size already written"))
c4.as=B.aA
B.a.i(c4.a,41)
c4.a7(c5.a)
c4.a7(c5.b)
c2=t.S
s=A.D(c2,c2)
r=A.D(c2,c2)
q=A.D(t.U,c2)
for(p=c5.r,o=p.length,n=0;n<p.length;p.length===o||(0,A.z)(p),++n){m=p[n]
l=m.a
c4.S(B.aA)
k=c4.y++
B.a.i(c4.a,46)
c3.setUint16(0,k,!0)
k=c4.a
j=c4.d
i=A.o(j)
h=new A.j(j,0,2,i.h("j<c.E>"))
h.v(j,0,2,i.h("c.E"))
B.a.m(k,h)
B.a.i(c4.a,m.b)
h=l.length
c3.setUint32(0,h,!0)
k=c4.a
i=c4.d
j=A.o(i)
g=new A.j(i,0,4,j.h("j<c.E>"))
g.v(i,0,4,j.h("c.E"))
B.a.m(k,g)
B.a.m(c4.a,J.bd(B.l.gJ(l),l.byteOffset,h))}for(p=c5.c,o=p.length,n=0;l=p.length,n<l;p.length===o||(0,A.z)(p),++n){f=p[n]
l=f.c
A.l5(l==null?b9:l.b,q,B.C,c4)
l=f.b
A.l5(l==null?b9:l.b,q,B.C,c4)}for(e=0,n=0;n<p.length;p.length===l||(0,A.z)(p),++n){f=p[n]
d=f.c
c=f.b
if(d!=null){b=q.j(0,d.b)
o=d.a
c4.S(B.J)
k=c4.e++
B.a.i(c4.a,28)
c3.setUint32(0,o.a,!0)
o=c4.a
j=c4.d
i=A.o(j)
h=new A.j(j,0,4,i.h("j<c.E>"))
h.v(j,0,4,i.h("c.E"))
B.a.m(o,h)
B.a.i(c4.a,f.a.a)
c3.setUint16(0,k,!0)
h=c4.a
o=c4.d
j=A.o(o)
i=new A.j(o,0,2,j.h("j<c.E>"))
i.v(o,0,2,j.h("c.E"))
B.a.m(h,i)
c3.setUint16(0,b==null?c0:b,!0)
o=c4.a
j=c4.d
i=A.o(j)
h=new A.j(j,0,2,i.h("j<c.E>"))
h.v(j,0,2,i.h("c.E"))
B.a.m(o,h)
s.C(0,e,k)
o=f.d
j=o==null
if(!j||f.e!=null){if(j)o=0
j=f.e
if(j==null)j=0
c4.S(B.J)
B.a.i(c4.a,53)
c3.setUint16(0,k,!0)
k=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,2,h.h("j<c.E>"))
g.v(i,0,2,h.h("c.E"))
B.a.m(k,g)
c3.setFloat32(0,o,!0)
o=c4.a
g=c4.d
k=A.o(g)
i=new A.j(g,0,4,k.h("j<c.E>"))
i.v(g,0,4,k.h("c.E"))
B.a.m(o,i)
c3.setFloat32(0,j,!0)
j=c4.a
i=c4.d
o=A.o(i)
k=new A.j(i,0,4,o.h("j<c.E>"))
k.v(i,0,4,o.h("c.E"))
B.a.m(j,k)}}if(c!=null){b=q.j(0,c.b)
o=c.a
k=c.c
k=k==null?b9:k.a
if(k==null)k=0
j=c.d
j=j==null?b9:j.a
if(j==null)j=0
i=c.e
if(i==null)i=4
h=c.f
if(h==null)h=1
c4.S(B.J)
g=c4.e++
B.a.i(c4.a,29)
c3.setUint32(0,o.a,!0)
o=c4.a
a=c4.d
a0=A.o(a)
a1=new A.j(a,0,4,a0.h("j<c.E>"))
a1.v(a,0,4,a0.h("c.E"))
B.a.m(o,a1)
B.a.i(c4.a,k)
B.a.i(c4.a,j)
B.a.i(c4.a,f.a.a)
c3.setFloat32(0,i,!0)
i=c4.a
j=c4.d
o=A.o(j)
k=new A.j(j,0,4,o.h("j<c.E>"))
k.v(j,0,4,o.h("c.E"))
B.a.m(i,k)
c3.setFloat32(0,h,!0)
h=c4.a
k=c4.d
o=A.o(k)
j=new A.j(k,0,4,o.h("j<c.E>"))
j.v(k,0,4,o.h("c.E"))
B.a.m(h,j)
c3.setUint16(0,g,!0)
j=c4.a
h=c4.d
o=A.o(h)
k=new A.j(h,0,2,o.h("j<c.E>"))
k.v(h,0,2,o.h("c.E"))
B.a.m(j,k)
c3.setUint16(0,b==null?c0:b,!0)
o=c4.a
k=c4.d
j=A.o(k)
i=new A.j(k,0,2,j.h("j<c.E>"))
i.v(k,0,2,j.h("c.E"))
B.a.m(o,i)
r.C(0,e,g)
o=f.d
k=o==null
if(!k||f.e!=null){if(k)o=0
k=f.e
if(k==null)k=0
c4.S(B.J)
B.a.i(c4.a,53)
c3.setUint16(0,g,!0)
g=c4.a
j=c4.d
i=A.o(j)
h=new A.j(j,0,2,i.h("j<c.E>"))
h.v(j,0,2,i.h("c.E"))
B.a.m(g,h)
c3.setFloat32(0,o,!0)
o=c4.a
h=c4.d
j=A.o(h)
i=new A.j(h,0,4,j.h("j<c.E>"))
i.v(h,0,4,j.h("c.E"))
B.a.m(o,i)
c3.setFloat32(0,k,!0)
k=c4.a
i=c4.d
o=A.o(i)
j=new A.j(i,0,4,o.h("j<c.E>"))
j.v(i,0,4,o.h("c.E"))
B.a.m(k,j)}}++e}a2=A.D(c2,c2)
for(c2=c5.d,p=c2.length,o=t.a,l=t.n,k=t.D,j=t.j,a3=0,n=0;n<c2.length;c2.length===p||(0,A.z)(c2),++n){a4=c2[n]
a5=A.h([],c1)
a6=A.h([],l)
for(i=a4.a,h=i.length,a7=0;a7<i.length;i.length===h||(0,A.z)(i),++a7){a8=i[a7]
switch(a8.a.a){case 0:j.a(a8)
B.a.i(a5,0)
B.a.m(a6,A.h([a8.b,a8.c],l))
break
case 1:k.a(a8)
B.a.i(a5,1)
B.a.m(a6,A.h([a8.b,a8.c],l))
break
case 2:o.a(a8)
B.a.i(a5,2)
B.a.m(a6,A.h([a8.b,a8.c,a8.d,a8.e,a8.f,a8.r],l))
break
case 3:B.a.i(a5,3)
break}}i=new Uint8Array(A.bL(a5))
h=new Float32Array(A.bL(a6))
c4.S(B.f3)
g=c4.f++
B.a.i(c4.a,27)
B.a.i(c4.a,a4.b.a)
c3.setUint16(0,g,!0)
a=c4.a
a0=c4.d
a1=A.o(a0)
a9=new A.j(a0,0,2,a1.h("j<c.E>"))
a9.v(a0,0,2,a1.h("c.E"))
B.a.m(a,a9)
a9=i.length
c3.setUint32(0,a9,!0)
a=c4.a
a1=c4.d
a0=A.o(a1)
b0=new A.j(a1,0,4,a0.h("j<c.E>"))
b0.v(a1,0,4,a0.h("c.E"))
B.a.m(a,b0)
B.a.m(c4.a,J.bd(B.l.gJ(i),i.byteOffset,a9))
a9=h.length
c3.setUint32(0,a9,!0)
i=c4.a
b0=c4.d
a=A.o(b0)
a0=new A.j(b0,0,4,a.h("j<c.E>"))
a0.v(b0,0,4,a.h("c.E"))
B.a.m(i,a0)
i=c4.a
b1=B.e.al(i.length,4)
if(b1!==0){a=$.cz()
a0=4-b1
a1=A.o(a)
b0=new A.j(a,0,a0,a1.h("j<c.E>"))
b0.v(a,0,a0,a1.h("c.E"))
B.a.m(i,b0)}B.a.m(c4.a,J.bd(B.ap.gJ(h),h.byteOffset,4*a9))
a2.C(0,a3,g);++a3}for(c2=c5.y,p=c2.length,n=0;n<c2.length;c2.length===p||(0,A.z)(c2),++n){b2=c2[n]
o=b2.a
l=b2.c
k=b2.b
j=b2.d
i=b2.f
i=i==null?b9:i.aD()
c4.S(B.f4)
h=c4.x++
B.a.i(c4.a,50)
c3.setUint16(0,h,!0)
h=c4.a
g=c4.d
a=A.o(g)
a0=new A.j(g,0,2,a.h("j<c.E>"))
a0.v(g,0,2,a.h("c.E"))
B.a.m(h,a0)
c3.setFloat32(0,o==null?0/0:o,!0)
o=c4.a
h=c4.d
g=A.o(h)
a=new A.j(h,0,4,g.h("j<c.E>"))
a.v(h,0,4,g.h("c.E"))
B.a.m(o,a)
c3.setFloat32(0,l==null?0/0:l,!0)
o=c4.a
l=c4.d
h=A.o(l)
g=new A.j(l,0,4,h.h("j<c.E>"))
g.v(l,0,4,h.h("c.E"))
B.a.m(o,g)
c3.setFloat32(0,k==null?0/0:k,!0)
o=c4.a
l=c4.d
k=A.o(l)
h=new A.j(l,0,4,k.h("j<c.E>"))
h.v(l,0,4,k.h("c.E"))
B.a.m(o,h)
c3.setFloat32(0,j==null?0/0:j,!0)
o=c4.a
l=c4.d
k=A.o(l)
j=new A.j(l,0,4,k.h("j<c.E>"))
j.v(l,0,4,k.h("c.E"))
B.a.m(o,j)
o=b2.e?1:0
B.a.i(c4.a,o)
o=c4.a
if(i!=null){l=i.length
B.a.i(o,l)
o=c4.a
b1=B.e.al(o.length,8)
if(b1!==0){k=$.cz()
j=8-b1
h=A.o(k)
g=new A.j(k,0,j,h.h("j<c.E>"))
g.v(k,0,j,h.h("c.E"))
B.a.m(o,g)}B.a.m(c4.a,J.bd(B.F.gJ(i),i.byteOffset,8*l))}else B.a.i(o,0)}for(c2=c5.f,p=c2.length,n=0;n<c2.length;c2.length===p||(0,A.z)(c2),++n){b3=c2[n]
o=b3.d
c4.S(B.f5)
l=c4.w++
B.a.i(c4.a,45)
c3.setUint16(0,l,!0)
l=c4.a
k=c4.d
j=A.o(k)
i=new A.j(k,0,2,j.h("j<c.E>"))
i.v(k,0,2,j.h("c.E"))
B.a.m(l,i)
c3.setFloat32(0,b3.b,!0)
i=c4.a
l=c4.d
k=A.o(l)
j=new A.j(l,0,4,k.h("j<c.E>"))
j.v(l,0,4,k.h("c.E"))
B.a.m(i,j)
c3.setFloat32(0,b3.c,!0)
j=c4.a
i=c4.d
l=A.o(i)
k=new A.j(i,0,4,l.h("j<c.E>"))
k.v(i,0,4,l.h("c.E"))
B.a.m(j,k)
B.a.i(c4.a,b3.e.a)
B.a.i(c4.a,b3.f.a)
B.a.i(c4.a,b3.r.a)
c3.setUint32(0,b3.w.a,!0)
k=c4.a
j=c4.d
l=A.o(j)
i=new A.j(j,0,4,l.h("j<c.E>"))
i.v(j,0,4,l.h("c.E"))
B.a.m(k,i)
if(o!=null){b4=B.L.ap(o)
o=b4.length
c3.setUint16(0,o,!0)
l=c4.a
k=c4.d
j=A.o(k)
i=new A.j(k,0,2,j.h("j<c.E>"))
i.v(k,0,2,j.h("c.E"))
B.a.m(l,i)
B.a.m(c4.a,J.bd(B.l.gJ(b4),b4.byteOffset,o))}else{c3.setUint16(0,0,!0)
o=c4.a
l=c4.d
k=A.o(l)
j=new A.j(l,0,2,k.h("j<c.E>"))
j.v(l,0,2,k.h("c.E"))
B.a.m(o,j)}b4=B.L.ap(b3.a)
o=b4.length
c3.setUint16(0,o,!0)
l=c4.a
k=c4.d
j=A.o(k)
i=new A.j(k,0,2,j.h("j<c.E>"))
i.v(k,0,2,j.h("c.E"))
B.a.m(l,i)
B.a.m(c4.a,J.bd(B.l.gJ(b4),b4.byteOffset,o))}for(c2=c5.z,p=c2.length,o=c5.w,l=c5.x,k=c5.e,n=0;n<c2.length;c2.length===p||(0,A.z)(c2),++n){a8=c2[n]
switch(a8.b.a){case 0:j=a8.d
if(s.ah(j)){i=a2.j(0,a8.c)
i.toString
h=s.j(0,j)
h.toString
B.C.dM(c4,i,h,a8.e)}if(r.ah(j)){i=a2.j(0,a8.c)
i.toString
j=r.j(0,j)
j.toString
B.C.dM(c4,i,j,a8.e)}break
case 1:j=a8.c
j.toString
if(!(j>=0&&j<k.length))return A.b(k,j)
b5=k[j]
j=s.j(0,a8.d)
j.toString
i=b5.ghr()
h=b5.ghq()
c4.S(B.o)
c4.ae()
B.a.i(c4.a,31)
c3.setUint16(0,j,!0)
j=c4.a
g=c4.d
a=A.o(g)
a0=new A.j(g,0,2,a.h("j<c.E>"))
a0.v(g,0,2,a.h("c.E"))
B.a.m(j,a0)
c3.setUint16(0,i.length,!0)
a0=c4.a
j=c4.d
g=A.o(j)
a=new A.j(j,0,2,g.h("j<c.E>"))
a.v(j,0,2,g.h("c.E"))
B.a.m(a0,a)
a=c4.a
b1=B.e.al(a.length,4)
if(b1!==0){j=$.cz()
g=4-b1
a0=A.o(j)
a1=new A.j(j,0,g,a0.h("j<c.E>"))
a1.v(j,0,g,a0.h("c.E"))
B.a.m(a,a1)}B.a.m(c4.a,i.gJ(i).aO(0,i.byteOffset,4*i.length))
c3.setUint16(0,h.length,!0)
j=c4.a
i=c4.d
g=A.o(i)
a=new A.j(i,0,2,g.h("j<c.E>"))
a.v(i,0,2,g.h("c.E"))
B.a.m(j,a)
a=c4.a
b1=B.e.al(a.length,2)
if(b1!==0){j=$.cz()
i=2-b1
g=A.o(j)
a0=new A.j(j,0,i,g.h("j<c.E>"))
a0.v(j,0,i,g.h("c.E"))
B.a.m(a,a0)}B.a.m(c4.a,h.gJ(h).aO(0,h.byteOffset,2*h.length))
break
case 2:j=s.j(0,a8.d)
j.toString
c4.S(B.o)
c4.ae()
B.a.i(c4.a,37)
c3.setUint16(0,j,!0)
j=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,2,h.h("j<c.E>"))
g.v(i,0,2,h.h("c.E"))
B.a.m(j,g)
break
case 3:c4.S(B.o)
c4.ae()
B.a.i(c4.a,38)
break
case 4:j=a2.j(0,a8.c)
j.toString
c4.S(B.o)
c4.ae()
B.a.i(c4.a,42)
c3.setUint16(0,j,!0)
j=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,2,h.h("j<c.E>"))
g.v(i,0,2,h.h("c.E"))
B.a.m(j,g)
break
case 5:c4.S(B.o)
c4.ae()
B.a.i(c4.a,43)
break
case 8:j=a8.f
j.toString
if(!(j>=0&&j<l.length))return A.b(l,j)
b6=l[j]
j=b6.e.aD()
c4.S(B.o)
i=c4.z++
B.a.i(c4.a,49)
c3.setUint16(0,i,!0)
i=c4.a
h=c4.d
g=A.o(h)
a=new A.j(h,0,2,g.h("j<c.E>"))
a.v(h,0,2,g.h("c.E"))
B.a.m(i,a)
c3.setFloat32(0,b6.a,!0)
a=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,4,h.h("j<c.E>"))
g.v(i,0,4,h.h("c.E"))
B.a.m(a,g)
c3.setFloat32(0,b6.b,!0)
g=c4.a
a=c4.d
i=A.o(a)
h=new A.j(a,0,4,i.h("j<c.E>"))
h.v(a,0,4,i.h("c.E"))
B.a.m(g,h)
c3.setFloat32(0,b6.c,!0)
h=c4.a
g=c4.d
i=A.o(g)
a=new A.j(g,0,4,i.h("j<c.E>"))
a.v(g,0,4,i.h("c.E"))
B.a.m(h,a)
c3.setFloat32(0,b6.d,!0)
a=c4.a
h=c4.d
i=A.o(h)
g=new A.j(h,0,4,i.h("j<c.E>"))
g.v(h,0,4,i.h("c.E"))
B.a.m(a,g)
i=j.length
B.a.i(c4.a,i)
h=c4.a
b1=B.e.al(h.length,8)
if(b1!==0){g=$.cz()
a=8-b1
a0=A.o(g)
a1=new A.j(g,0,a,a0.h("j<c.E>"))
a1.v(g,0,a,a0.h("c.E"))
B.a.m(h,a1)}B.a.m(c4.a,J.bd(B.F.gJ(j),j.byteOffset,8*i))
break
case 9:j=a8.c
j.toString
c4.S(B.o)
c4.ae()
B.a.i(c4.a,51)
c3.setUint16(0,j,!0)
j=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,2,h.h("j<c.E>"))
g.v(i,0,2,h.h("c.E"))
B.a.m(j,g)
break
case 6:j=a8.c
j.toString
i=a8.d
h=s.j(0,i)
i=r.j(0,i)
g=a8.e
c4.S(B.o)
c4.ae()
B.a.i(c4.a,44)
c3.setUint16(0,j,!0)
j=c4.a
a=c4.d
a0=A.o(a)
a1=new A.j(a,0,2,a0.h("j<c.E>"))
a1.v(a,0,2,a0.h("c.E"))
B.a.m(j,a1)
c3.setUint16(0,h==null?c0:h,!0)
j=c4.a
h=c4.d
a=A.o(h)
a0=new A.j(h,0,2,a.h("j<c.E>"))
a0.v(h,0,2,a.h("c.E"))
B.a.m(j,a0)
c3.setUint16(0,i==null?c0:i,!0)
j=c4.a
i=c4.d
h=A.o(i)
a=new A.j(i,0,2,h.h("j<c.E>"))
a.v(i,0,2,h.h("c.E"))
B.a.m(j,a)
c3.setUint16(0,g==null?c0:g,!0)
j=c4.a
i=c4.d
h=A.o(i)
g=new A.j(i,0,2,h.h("j<c.E>"))
g.v(i,0,2,h.h("c.E"))
B.a.m(j,g)
break
case 7:j=a8.c
j.toString
if(!(j>=0&&j<o.length))return A.b(o,j)
b7=o[j]
j=b7.b
i=j.a
h=j.b
g=b7.c
g=g==null?b9:g.aD()
c4.S(B.o)
c4.ae()
B.a.i(c4.a,47)
c3.setUint16(0,b7.a,!0)
a=c4.a
a0=c4.d
a1=A.o(a0)
a9=new A.j(a0,0,2,a1.h("j<c.E>"))
a9.v(a0,0,2,a1.h("c.E"))
B.a.m(a,a9)
c3.setFloat32(0,i,!0)
a9=c4.a
a=c4.d
a0=A.o(a)
a1=new A.j(a,0,4,a0.h("j<c.E>"))
a1.v(a,0,4,a0.h("c.E"))
B.a.m(a9,a1)
c3.setFloat32(0,h,!0)
a1=c4.a
a9=c4.d
a=A.o(a9)
a0=new A.j(a9,0,4,a.h("j<c.E>"))
a0.v(a9,0,4,a.h("c.E"))
B.a.m(a1,a0)
c3.setFloat32(0,j.c-i,!0)
i=c4.a
a0=c4.d
a=A.o(a0)
a1=new A.j(a0,0,4,a.h("j<c.E>"))
a1.v(a0,0,4,a.h("c.E"))
B.a.m(i,a1)
c3.setFloat32(0,j.d-h,!0)
h=c4.a
j=c4.d
i=A.o(j)
a=new A.j(j,0,4,i.h("j<c.E>"))
a.v(j,0,4,i.h("c.E"))
B.a.m(h,a)
j=c4.a
if(g!=null){i=g.length
B.a.i(j,i)
j=c4.a
b1=B.e.al(j.length,8)
if(b1!==0){h=$.cz()
a=8-b1
a0=A.o(h)
a1=new A.j(h,0,a,a0.h("j<c.E>"))
a1.v(h,0,a,a0.h("c.E"))
B.a.m(j,a1)}B.a.m(c4.a,J.bd(B.F.gJ(g),g.byteOffset,8*i))}else B.a.i(j,0)
break}}if(c4.b)A.Q(A.K("done() must not be called more than once on the same VectorGraphicsBuffer."))
b8=J.de(B.l.gJ(new Uint8Array(A.bL(c4.a))))
c4.a=A.h([],c1)
c4.b=!0
return J.ka(B.ao.gJ(b8))},
lu(a){var s,r,q,p,o,n=a.length,m=0
for(;;){if(m<n){s=a.charCodeAt(m)
s=!(s===9||s===10||s===13)}else s=!1
if(!s)break;++m}if(m===n)return a
r=new A.bj("")
q=0
do{if(q<m)r.a+=B.c.G(a,q,m)
r.a+=" ";++m
p=m
for(;;){s=p<n
if(s){if(!(p>=0))return A.b(a,p)
o=a.charCodeAt(p)
o=!(o===9||o===10||o===13)}else o=!1
if(!o)break;++p}if(s){q=m
m=p
continue}else break}while(!0)
if(m<n)r.a+=B.c.X(a,m)
s=r.a
return s.charCodeAt(0)==0?s:s},
dc(a){var s,r,q,p,o=B.c.aq(a,"\r")
if(o<0)return a
s=a.length
r=0
q=""
do{q=(r<o?q+B.c.G(a,r,o):q)+"\n"
r=o+1
if(r<s){if(!(r>=0))return A.b(a,r)
p=a.charCodeAt(r)===10}else p=!1
if(p)++r
o=B.c.Z(a,"\r",r)}while(o>=0)
s=r<s?q+B.c.X(a,r):q
return s.charCodeAt(0)==0?s:s},
pY(a){var s,r=B.c.aq(a,":")
if(r>0){s=B.c.G(a,0,r)
return new A.d0(B.c.X(a,r+1),s)}return new A.d0(a,null)},
lx(a,b){return new A.fW(a,B.a7,!1,!1,!1,!1,!1,b,!1,!1)}},B={}
var w=[A,J,B]
var $={}
A.jA.prototype={}
J.f9.prototype={
n(a,b){return a===b},
gu(a){return A.cR(a)},
k(a){return"Instance of '"+A.ft(a)+"'"},
gN(a){return A.bp(A.jW(this))}}
J.fb.prototype={
k(a){return String(a)},
gu(a){return a?519018:218159},
gN(a){return A.bp(t.k4)},
$iI:1,
$iai:1}
J.dv.prototype={
n(a,b){return null==b},
k(a){return"null"},
gu(a){return 0},
$iI:1}
J.dw.prototype={$iM:1}
J.bW.prototype={
gu(a){return 0},
gN(a){return B.eO},
k(a){return String(a)}}
J.fs.prototype={}
J.cl.prototype={}
J.bw.prototype={
k(a){var s=a[$.lR()]
if(s==null)s=a[$.k5()]
if(s==null)return this.dX(a)
return"JavaScript function for "+J.bO(s)},
$ic4:1}
J.cK.prototype={
gu(a){return 0},
k(a){return String(a)}}
J.cL.prototype={
gu(a){return 0},
k(a){return String(a)}}
J.w.prototype={
i(a,b){A.U(a).c.a(b)
a.$flags&1&&A.V(a,29)
a.push(b)},
m(a,b){var s
A.U(a).h("k<1>").a(b)
a.$flags&1&&A.V(a,"addAll",2)
if(Array.isArray(b)){this.e0(a,b)
return}for(s=J.aj(b);s.p();)a.push(s.gB())},
e0(a,b){var s,r
t.dG.a(b)
s=b.length
if(s===0)return
if(a===b)throw A.f(A.ak(a))
for(r=0;r<s;++r)a.push(b[r])},
fc(a){a.$flags&1&&A.V(a,"clear","clear")
a.length=0},
a0(a,b){var s,r
A.U(a).h("~(1)").a(b)
s=a.length
for(r=0;r<s;++r){b.$1(a[r])
if(a.length!==s)throw A.f(A.ak(a))}},
aC(a,b){var s,r=A.hK(a.length,"",!1,t.N)
for(s=0;s<a.length;++s)this.C(r,s,A.i(a[s]))
return r.join(b)},
a2(a,b){return A.bk(a,b,null,A.U(a).c)},
fT(a,b,c,d){var s,r,q
d.a(b)
A.U(a).l(d).h("1(1,2)").a(c)
s=a.length
for(r=b,q=0;q<s;++q){r=c.$2(r,a[q])
if(a.length!==s)throw A.f(A.ak(a))}return r},
R(a,b){if(!(b>=0&&b<a.length))return A.b(a,b)
return a[b]},
gT(a){if(a.length>0)return a[0]
throw A.f(A.b_())},
gM(a){var s=a.length
if(s>0)return a[s-1]
throw A.f(A.b_())},
c6(a,b,c,d,e){var s,r,q,p,o
A.U(a).h("k<1>").a(d)
a.$flags&2&&A.V(a,5)
A.cS(b,c,a.length)
s=c-b
if(s===0)return
A.an(e,"skipCount")
if(t.gs.b(d)){r=d
q=e}else{r=J.hu(d,e).c0(0,!1)
q=0}p=J.bb(r)
if(q+s>p.gq(r))throw A.f(A.mR())
if(q<b)for(o=s-1;o>=0;--o)a[b+o]=p.j(r,q+o)
else for(o=0;o<s;++o)a[b+o]=p.j(r,q+o)},
cU(a,b){var s,r
A.U(a).h("ai(1)").a(b)
s=a.length
for(r=0;r<s;++r){if(b.$1(a[r]))return!0
if(a.length!==s)throw A.f(A.ak(a))}return!1},
gdj(a){return new A.aG(a,A.U(a).h("aG<1>"))},
c7(a,b){var s,r,q,p,o,n=A.U(a)
n.h("e(1,1)?").a(b)
a.$flags&2&&A.V(a,"sort")
s=a.length
if(s<2)return
if(b==null)b=J.op()
if(s===2){r=a[0]
q=a[1]
n=b.$2(r,q)
if(typeof n!=="number")return n.ho()
if(n>0){a[0]=q
a[1]=r}return}p=0
if(n.c.b(null))for(o=0;o<a.length;++o)if(a[o]===void 0){a[o]=null;++p}a.sort(A.p2(b,2))
if(p>0)this.eE(a,p)},
eE(a,b){var s,r=a.length
for(;s=r-1,r>0;r=s)if(a[s]===null){a[s]=void 0;--b
if(b===0)break}},
I(a,b){var s
for(s=0;s<a.length;++s)if(J.a4(a[s],b))return!0
return!1},
k(a){return A.hF(a,"[","]")},
gE(a){return new J.dg(a,a.length,A.U(a).h("dg<1>"))},
gu(a){return A.cR(a)},
gq(a){return a.length},
sq(a,b){a.$flags&1&&A.V(a,"set length","change the length of")
if(b<0)throw A.f(A.a8(b,0,null,"newLength",null))
if(b>a.length)A.U(a).c.a(null)
a.length=b},
j(a,b){if(!(b>=0&&b<a.length))throw A.f(A.j8(a,b))
return a[b]},
C(a,b,c){A.U(a).c.a(c)
a.$flags&2&&A.V(a)
if(!(b>=0&&b<a.length))throw A.f(A.j8(a,b))
a[b]=c},
gN(a){return A.bp(A.U(a))},
$it:1,
$ik:1,
$im:1}
J.fa.prototype={
hi(a){var s,r,q
if(!Array.isArray(a))return null
s=a.$flags|0
if((s&4)!==0)r="const, "
else if((s&2)!==0)r="unmodifiable, "
else r=(s&1)!==0?"fixed, ":""
q="Instance of '"+A.ft(a)+"'"
if(r==="")return q
return q+" ("+r+"length: "+a.length+")"}}
J.hG.prototype={}
J.dg.prototype={
gB(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s,r=this,q=r.a,p=q.length
if(r.b!==p){q=A.z(q)
throw A.f(q)}s=r.c
if(s>=p){r.d=null
return!1}r.d=q[s]
r.c=s+1
return!0},
$iE:1}
J.cJ.prototype={
aZ(a,b){var s
A.l_(b)
if(a<b)return-1
else if(a>b)return 1
else if(a===b){if(a===0){s=this.gbS(b)
if(this.gbS(a)===s)return 0
if(this.gbS(a))return-1
return 1}return 0}else if(isNaN(a)){if(isNaN(b))return 0
return 1}else return-1},
gbS(a){return a===0?1/a<0:a<0},
hg(a){var s
if(a>=-2147483648&&a<=2147483647)return a|0
if(isFinite(a)){s=a<0?Math.ceil(a):Math.floor(a)
return s+0}throw A.f(A.ad(""+a+".toInt()"))},
bM(a){var s,r
if(a>=0){if(a<=2147483647){s=a|0
return a===s?s:s+1}}else if(a>=-2147483648)return a|0
r=Math.ceil(a)
if(isFinite(r))return r
throw A.f(A.ad(""+a+".ceil()"))},
aR(a){if(a>0){if(a!==1/0)return Math.round(a)}else if(a>-1/0)return 0-Math.round(0-a)
throw A.f(A.ad(""+a+".round()"))},
a8(a,b,c){if(B.e.aZ(b,c)>0)throw A.f(A.lk(b))
if(this.aZ(a,b)<0)return b
if(this.aZ(a,c)>0)return c
return a},
c1(a,b){var s,r,q,p,o
if(b<2||b>36)throw A.f(A.a8(b,2,36,"radix",null))
s=a.toString(b)
r=s.length
q=r-1
if(!(q>=0))return A.b(s,q)
if(s.charCodeAt(q)!==41)return s
p=/^([\da-z]+)(?:\.([\da-z]+))?\(e\+(\d+)\)$/.exec(s)
if(p==null)A.Q(A.ad("Unexpected toString result: "+s))
r=p.length
if(1>=r)return A.b(p,1)
s=p[1]
if(3>=r)return A.b(p,3)
o=+p[3]
r=p[2]
if(r!=null){s+=r
o-=r.length}return s+B.c.au("0",o)},
k(a){if(a===0&&1/a<0)return"-0.0"
else return""+a},
gu(a){var s,r,q,p,o=a|0
if(a===o)return o&536870911
s=Math.abs(a)
r=Math.log(s)/0.6931471805599453|0
q=Math.pow(2,r)
p=s<1?s/q:q/s
return((p*9007199254740992|0)+(p*3542243181176521|0))*599197+r*1259&536870911},
al(a,b){var s=a%b
if(s===0)return 0
if(s>0)return s
return s+b},
dY(a,b){if((a|0)===a)if(b>=1||b<-1)return a/b|0
return this.cL(a,b)},
ag(a,b){return(a|0)===a?a/b|0:this.cL(a,b)},
cL(a,b){var s=a/b
if(s>=-2147483648&&s<=2147483647)return s|0
if(s>0){if(s!==1/0)return Math.floor(s)}else if(s>-1/0)return Math.ceil(s)
throw A.f(A.ad("Result of truncating division is "+A.i(s)+": "+A.i(a)+" ~/ "+b))},
Y(a,b){var s
if(a>0)s=this.eI(a,b)
else{s=b>31?31:b
s=a>>s>>>0}return s},
eI(a,b){return b>31?0:a>>>b},
gN(a){return A.bp(t.cZ)},
$ibu:1,
$iv:1,
$iaB:1}
J.du.prototype={
gN(a){return A.bp(t.S)},
$iI:1,
$ie:1}
J.fc.prototype={
gN(a){return A.bp(t.i)},
$iI:1}
J.bV.prototype={
bH(a,b,c){var s=b.length
if(c>s)throw A.f(A.a8(c,0,s,null,null))
return new A.h9(b,a,c)},
bd(a,b){return this.bH(a,b,0)},
bV(a,b,c){var s,r,q,p,o=null
if(c<0||c>b.length)throw A.f(A.a8(c,0,b.length,o,o))
s=a.length
r=b.length
if(c+s>r)return o
for(q=0;q<s;++q){p=c+q
if(!(p>=0&&p<r))return A.b(b,p)
if(b.charCodeAt(p)!==a.charCodeAt(q))return o}return new A.ec(c,a)},
aB(a,b){var s=b.length,r=a.length
if(s>r)return!1
return b===this.X(a,r-s)},
bl(a,b,c){return A.dd(a,b,c)},
aQ(a,b,c){A.jI(0,0,a.length,"startIndex")
return A.lM(a,b,c,0)},
aI(a,b){var s
if(typeof b=="string")return A.h(a.split(b),t.s)
else{if(b instanceof A.c8){s=b.e
s=!(s==null?b.e=b.e3():s)}else s=!1
if(s)return A.h(a.split(b.b),t.s)
else return this.ea(a,b)}},
hc(a,b,c,d){var s=A.cS(b,c,a.length)
return A.lN(a,b,s,d)},
ea(a,b){var s,r,q,p,o,n,m=A.h([],t.s)
for(s=J.ju(b,a),s=s.gE(s),r=0,q=1;s.p();){p=s.gB()
o=p.gbp()
n=p.gbi()
q=n-o
if(q===0&&r===o)continue
B.a.i(m,this.G(a,r,o))
r=n}if(r<a.length||q>0)B.a.i(m,this.X(a,r))
return m},
av(a,b,c){var s
if(c<0||c>a.length)throw A.f(A.a8(c,0,a.length,null,null))
if(typeof b=="string"){s=c+b.length
if(s>a.length)return!1
return b===a.substring(c,s)}return J.my(b,a,c)!=null},
a3(a,b){return this.av(a,b,0)},
G(a,b,c){return a.substring(b,A.cS(b,c,a.length))},
X(a,b){return this.G(a,b,null)},
hh(a){return a.toUpperCase()},
K(a){var s,r,q,p=a.trim(),o=p.length
if(o===0)return p
if(0>=o)return A.b(p,0)
if(p.charCodeAt(0)===133){s=J.mV(p,1)
if(s===o)return""}else s=0
r=o-1
if(!(r>=0))return A.b(p,r)
q=p.charCodeAt(r)===133?J.mW(p,r):o
if(s===0&&q===o)return p
return p.substring(s,q)},
au(a,b){var s,r
if(0>=b)return""
if(b===1||a.length===0)return a
if(b!==b>>>0)throw A.f(B.b_)
for(s=a,r="";;){if((b&1)===1)r=s+r
b=b>>>1
if(b===0)break
s+=s}return r},
dd(a,b,c){var s=b-a.length
if(s<=0)return a
return this.au(c,s)+a},
Z(a,b,c){var s
if(c<0||c>a.length)throw A.f(A.a8(c,0,a.length,null,null))
s=a.indexOf(b,c)
return s},
aq(a,b){return this.Z(a,b,0)},
I(a,b){return A.pZ(a,b,0)},
aZ(a,b){var s
A.q(b)
if(a===b)s=0
else s=a<b?-1:1
return s},
k(a){return a},
gu(a){var s,r,q
for(s=a.length,r=0,q=0;q<s;++q){r=r+a.charCodeAt(q)&536870911
r=r+((r&524287)<<10)&536870911
r^=r>>6}r=r+((r&67108863)<<3)&536870911
r^=r>>11
return r+((r&16383)<<15)&536870911},
gN(a){return A.bp(t.N)},
gq(a){return a.length},
$iI:1,
$ibu:1,
$ihN:1,
$ia:1}
A.c_.prototype={
gE(a){return new A.dh(J.aj(this.gaM()),A.x(this).h("dh<1,2>"))},
gq(a){return J.aC(this.gaM())},
a2(a,b){var s=A.x(this)
return A.mE(J.hu(this.gaM(),b),s.c,s.y[1])},
R(a,b){return A.x(this).y[1].a(J.ht(this.gaM(),b))},
k(a){return J.bO(this.gaM())}}
A.dh.prototype={
p(){return this.a.p()},
gB(){return this.$ti.y[1].a(this.a.gB())},
$iE:1}
A.c3.prototype={
gaM(){return this.a}}
A.ev.prototype={$it:1}
A.es.prototype={
j(a,b){return this.$ti.y[1].a(J.ms(this.a,b))},
C(a,b,c){var s=this.$ti
J.mt(this.a,b,s.c.a(s.y[1].a(c)))},
sq(a,b){J.mz(this.a,b)},
i(a,b){var s=this.$ti
J.bN(this.a,s.c.a(s.y[1].a(b)))},
$it:1,
$im:1}
A.di.prototype={
gaM(){return this.a}}
A.dy.prototype={
k(a){return"LateInitializationError: "+this.a}}
A.aL.prototype={
gq(a){return this.a.length},
j(a,b){var s=this.a
if(!(b>=0&&b<s.length))return A.b(s,b)
return s.charCodeAt(b)}}
A.hX.prototype={}
A.t.prototype={}
A.X.prototype={
gE(a){var s=this
return new A.aE(s,s.gq(s),A.x(s).h("aE<X.E>"))},
fS(a,b){var s,r,q=this
A.x(q).h("ai(X.E)").a(b)
s=q.gq(q)
for(r=0;r<s;++r){if(!b.$1(q.R(0,r)))return!1
if(s!==q.gq(q))throw A.f(A.ak(q))}return!0},
aC(a,b){var s,r,q,p=this,o=p.gq(p)
if(b.length!==0){if(o===0)return""
s=A.i(p.R(0,0))
if(o!==p.gq(p))throw A.f(A.ak(p))
for(r=s,q=1;q<o;++q){r=r+b+A.i(p.R(0,q))
if(o!==p.gq(p))throw A.f(A.ak(p))}return r.charCodeAt(0)==0?r:r}else{for(q=0,r="";q<o;++q){r+=A.i(p.R(0,q))
if(o!==p.gq(p))throw A.f(A.ak(p))}return r.charCodeAt(0)==0?r:r}},
bT(a){return this.aC(0,"")},
a2(a,b){return A.bk(this,b,null,A.x(this).h("X.E"))}}
A.j.prototype={
v(a,b,c,d){var s,r=this.b
A.an(r,"start")
s=this.c
if(s!=null){A.an(s,"end")
if(r>s)throw A.f(A.a8(r,0,s,"start",null))}},
gec(){var s=J.aC(this.a),r=this.c
if(r==null||r>s)return s
return r},
geJ(){var s=J.aC(this.a),r=this.b
if(r>s)return s
return r},
gq(a){var s,r=J.aC(this.a),q=this.b
if(q>=r)return 0
s=this.c
if(s==null||s>=r)return r-q
return s-q},
R(a,b){var s=this,r=s.geJ()+b
if(b<0||r>=s.gec())throw A.f(A.f8(b,s.gq(0),s,null,"index"))
return J.ht(s.a,r)},
a2(a,b){var s,r,q=this
A.an(b,"count")
s=q.b+b
r=q.c
if(r!=null&&s>=r)return new A.dr(q.$ti.h("dr<1>"))
return A.bk(q.a,s,r,q.$ti.c)},
dk(a,b){var s,r,q,p=this
A.an(b,"count")
s=p.c
r=p.b
q=r+b
if(s==null)return A.bk(p.a,r,q,p.$ti.c)
else{if(s<q)return p
return A.bk(p.a,r,q,p.$ti.c)}},
c0(a,b){var s,r,q,p=this,o=p.b,n=p.a,m=J.bb(n),l=m.gq(n),k=p.c
if(k!=null&&k<l)l=k
s=l-o
if(s<=0){n=p.$ti.c
return b?J.ko(0,n):J.kn(0,n)}r=A.hK(s,m.R(n,o),b,p.$ti.c)
for(q=1;q<s;++q){B.a.C(r,q,m.R(n,o+q))
if(m.gq(n)<l)throw A.f(A.ak(p))}return r},
dl(a){return this.c0(0,!0)}}
A.aE.prototype={
gB(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s,r=this,q=r.a,p=J.bb(q),o=p.gq(q)
if(r.b!==o)throw A.f(A.ak(q))
s=r.c
if(s>=o){r.d=null
return!1}r.d=p.R(q,s);++r.c
return!0},
$iE:1}
A.cb.prototype={
gE(a){var s=this.a
return new A.dE(s.gE(s),this.b,A.x(this).h("dE<1,2>"))},
gq(a){var s=this.a
return s.gq(s)},
R(a,b){var s=this.a
return this.b.$1(s.R(s,b))}}
A.dq.prototype={$it:1}
A.dE.prototype={
p(){var s=this,r=s.b
if(r.p()){s.a=s.c.$1(r.gB())
return!0}s.a=null
return!1},
gB(){var s=this.a
return s==null?this.$ti.y[1].a(s):s},
$iE:1}
A.b1.prototype={
gq(a){return J.aC(this.a)},
R(a,b){return this.b.$1(J.ht(this.a,b))}}
A.bF.prototype={
gE(a){return new A.cm(J.aj(this.a),this.b,this.$ti.h("cm<1>"))}}
A.cm.prototype={
p(){var s,r
for(s=this.a,r=this.b;s.p();)if(r.$1(s.gB()))return!0
return!1},
gB(){return this.a.gB()},
$iE:1}
A.bD.prototype={
a2(a,b){A.df(b,"count",t.S)
A.an(b,"count")
return new A.bD(this.a,this.b+b,A.x(this).h("bD<1>"))},
gE(a){var s=this.a
return new A.e9(s.gE(s),this.b,A.x(this).h("e9<1>"))}}
A.cI.prototype={
gq(a){var s=this.a,r=s.gq(s)-this.b
if(r>=0)return r
return 0},
a2(a,b){A.df(b,"count",t.S)
A.an(b,"count")
return new A.cI(this.a,this.b+b,this.$ti)},
$it:1}
A.e9.prototype={
p(){var s,r
for(s=this.a,r=0;r<this.b;++r)s.p()
this.b=0
return s.p()},
gB(){return this.a.gB()},
$iE:1}
A.dr.prototype={
gE(a){return B.aT},
gq(a){return 0},
R(a,b){throw A.f(A.a8(b,0,0,"index",null))},
a2(a,b){A.an(b,"count")
return this}}
A.ds.prototype={
p(){return!1},
gB(){throw A.f(A.b_())},
$iE:1}
A.c6.prototype={
gq(a){return J.aC(this.a)},
R(a,b){return new A.a_(b+this.b,J.ht(this.a,b))},
a2(a,b){A.df(b,"count",t.S)
A.an(b,"count")
return new A.c6(J.hu(this.a,b),b+this.b,A.x(this).h("c6<1>"))},
gE(a){return new A.c7(J.aj(this.a),this.b,A.x(this).h("c7<1>"))}}
A.cH.prototype={
a2(a,b){A.df(b,"count",t.S)
A.an(b,"count")
return new A.cH(J.hu(this.a,b),this.b+b,this.$ti)},
$it:1}
A.c7.prototype={
p(){if(++this.c>=0&&this.a.p())return!0
this.c=-2
return!1},
gB(){var s=this.c
return s>=0?new A.a_(this.b+s,this.a.gB()):A.Q(A.b_())},
$iE:1}
A.O.prototype={
sq(a,b){throw A.f(A.ad("Cannot change the length of a fixed-length list"))},
i(a,b){A.o(a).h("O.E").a(b)
throw A.f(A.ad("Cannot add to a fixed-length list"))}}
A.bY.prototype={
C(a,b,c){A.x(this).h("bY.E").a(c)
throw A.f(A.ad("Cannot modify an unmodifiable list"))},
sq(a,b){throw A.f(A.ad("Cannot change the length of an unmodifiable list"))},
i(a,b){A.x(this).h("bY.E").a(b)
throw A.f(A.ad("Cannot add to an unmodifiable list"))}}
A.cY.prototype={}
A.aG.prototype={
gq(a){return J.aC(this.a)},
R(a,b){var s=this.a,r=J.bb(s)
return r.R(s,r.gq(s)-1-b)}}
A.i2.prototype={}
A.eP.prototype={}
A.a_.prototype={$r:"+(1,2)",$s:1}
A.cs.prototype={$r:"+column,line(1,2)",$s:2}
A.eD.prototype={$r:"+dashed,needs(1,2)",$s:3}
A.ct.prototype={$r:"+dashes,parts(1,2)",$s:4}
A.d0.prototype={$r:"+local,prefix(1,2)",$s:6}
A.d1.prototype={$r:"+memory,work(1,2)",$s:7}
A.d2.prototype={$r:"+paths,work(1,2)",$s:8}
A.d3.prototype={$r:"+(1,2,3)",$s:10}
A.eE.prototype={$r:"+counted,dashes,drawn(1,2,3)",$s:11}
A.eF.prototype={$r:"+(1,2,3,4)",$s:12}
A.eG.prototype={$r:"+a,b,g,r(1,2,3,4)",$s:13}
A.eH.prototype={$r:"+a,h,l,s(1,2,3,4)",$s:14}
A.eI.prototype={$r:"+(1,2,3,4,5)",$s:15}
A.eJ.prototype={$r:"+(1,2,3,4,5,6,7,8)",$s:16}
A.cC.prototype={
k(a){return A.jE(this)},
gbO(){return new A.aR(this.fP(),A.x(this).h("aR<aq<1,2>>"))},
fP(){var s=this
return function(){var r=0,q=1,p=[],o,n,m,l,k
return function $async$gbO(a,b,c){if(b===1){p.push(c)
r=q}for(;;)switch(r){case 0:o=s.gd9(),o=o.gE(o),n=A.x(s),m=n.y[1],n=n.h("aq<1,2>")
case 2:if(!o.p()){r=3
break}l=o.gB()
k=s.j(0,l)
r=4
return a.b=new A.aq(l,k==null?m.a(k):k,n),1
case 4:r=2
break
case 3:return 0
case 1:return a.c=p.at(-1),3}}}},
$iaN:1}
A.ag.prototype={
gq(a){return this.b.length},
gcs(){var s=this.$keys
if(s==null){s=Object.keys(this.a)
this.$keys=s}return s},
ah(a){if(typeof a!="string")return!1
if("__proto__"===a)return!1
return this.a.hasOwnProperty(a)},
j(a,b){if(!this.ah(b))return null
return this.b[this.a[b]]},
a0(a,b){var s,r,q,p
this.$ti.h("~(1,2)").a(b)
s=this.gcs()
r=this.b
for(q=s.length,p=0;p<q;++p)b.$2(s[p],r[p])},
gd9(){return new A.ew(this.gcs(),this.$ti.h("ew<1>"))}}
A.ew.prototype={
gq(a){return this.a.length},
gE(a){var s=this.a
return new A.co(s,s.length,this.$ti.h("co<1>"))}}
A.co.prototype={
gB(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s=this,r=s.c
if(r>=s.b){s.d=null
return!1}s.d=s.a[r]
s.c=r+1
return!0},
$iE:1}
A.c5.prototype={
ba(){var s=this,r=s.$map
if(r==null){r=new A.dx(s.$ti.h("dx<1,2>"))
A.lo(s.a,r)
s.$map=r}return r},
j(a,b){return this.ba().j(0,b)},
a0(a,b){this.$ti.h("~(1,2)").a(b)
this.ba().a0(0,b)},
gd9(){var s=this.ba()
return new A.W(s,A.x(s).h("W<1>"))},
gq(a){return this.ba().a}}
A.dm.prototype={}
A.cD.prototype={
gq(a){return this.b},
gE(a){var s,r=this,q=r.$keys
if(q==null){q=Object.keys(r.a)
r.$keys=q}s=q
return new A.co(s,s.length,r.$ti.h("co<1>"))},
I(a,b){if("__proto__"===b)return!1
return this.a.hasOwnProperty(b)}}
A.e1.prototype={}
A.i3.prototype={
ad(a){var s,r,q=this,p=new RegExp(q.a).exec(a)
if(p==null)return null
s=Object.create(null)
r=q.b
if(r!==-1)s.arguments=p[r+1]
r=q.c
if(r!==-1)s.argumentsExpr=p[r+1]
r=q.d
if(r!==-1)s.expr=p[r+1]
r=q.e
if(r!==-1)s.method=p[r+1]
r=q.f
if(r!==-1)s.receiver=p[r+1]
return s}}
A.dP.prototype={
k(a){return"Null check operator used on a null value"}}
A.fd.prototype={
k(a){var s,r=this,q="NoSuchMethodError: method not found: '",p=r.b
if(p==null)return"NoSuchMethodError: "+r.a
s=r.c
if(s==null)return q+p+"' ("+r.a+")"
return q+p+"' on '"+s+"' ("+r.a+")"}}
A.fM.prototype={
k(a){var s=this.a
return s.length===0?"Error":"Error: "+s}}
A.hM.prototype={
k(a){return"Throw of null ('"+(this.a===null?"null":"undefined")+"' from JavaScript)"}}
A.h8.prototype={
k(a){var s,r=this.b
if(r!=null)return r
r=this.a
s=r!==null&&typeof r==="object"?r.stack:null
return this.b=s==null?"":s}}
A.bP.prototype={
k(a){var s=this.constructor,r=s==null?null:s.name
return"Closure '"+A.lQ(r==null?"unknown":r)+"'"},
gN(a){var s=A.k_(this)
return A.bp(s==null?A.o(this):s)},
$ic4:1,
ghn(){return this},
$C:"$1",
$R:1,
$D:null}
A.eX.prototype={$C:"$0",$R:0}
A.eY.prototype={$C:"$2",$R:2}
A.fG.prototype={}
A.fD.prototype={
k(a){var s=this.$static_name
if(s==null)return"Closure of unknown static method"
return"Closure '"+A.lQ(s)+"'"}}
A.cA.prototype={
n(a,b){if(b==null)return!1
if(this===b)return!0
if(!(b instanceof A.cA))return!1
return this.$_target===b.$_target&&this.a===b.a},
gu(a){return(A.jm(this.a)^A.cR(this.$_target))>>>0},
k(a){return"Closure '"+this.$_name+"' of "+("Instance of '"+A.ft(this.a)+"'")}}
A.fB.prototype={
k(a){return"RuntimeError: "+this.a}}
A.b0.prototype={
gq(a){return this.a},
gbO(){return new A.bx(this,A.x(this).h("bx<1,2>"))},
ah(a){var s,r
if(typeof a=="string"){s=this.b
if(s==null)return!1
return s[a]!=null}else if(typeof a=="number"&&(a&0x3fffffff)===a){r=this.c
if(r==null)return!1
return r[a]!=null}else return this.fV(a)},
fV(a){var s=this.d
if(s==null)return!1
return this.b0(this.cq(s,a),a)>=0},
m(a,b){A.x(this).h("aN<1,2>").a(b).a0(0,new A.hI(this))},
j(a,b){var s,r,q,p,o=null
if(typeof b=="string"){s=this.b
if(s==null)return o
r=s[b]
q=r==null?o:r.b
return q}else if(typeof b=="number"&&(b&0x3fffffff)===b){p=this.c
if(p==null)return o
r=p[b]
q=r==null?o:r.b
return q}else return this.fW(b)},
fW(a){var s,r,q=this.d
if(q==null)return null
s=this.cq(q,a)
r=this.b0(s,a)
if(r<0)return null
return s[r].b},
C(a,b,c){var s,r,q=this,p=A.x(q)
p.c.a(b)
p.y[1].a(c)
if(typeof b=="string"){s=q.b
q.cc(s==null?q.b=q.by():s,b,c)}else if(typeof b=="number"&&(b&0x3fffffff)===b){r=q.c
q.cc(r==null?q.c=q.by():r,b,c)}else q.fY(b,c)},
fY(a,b){var s,r,q,p,o=this,n=A.x(o)
n.c.a(a)
n.y[1].a(b)
s=o.d
if(s==null)s=o.d=o.by()
r=o.bj(a)
q=s[r]
if(q==null)s[r]=[o.bz(a,b)]
else{p=o.b0(q,a)
if(p>=0)q[p].b=b
else q.push(o.bz(a,b))}},
bk(a,b){var s,r,q=this,p=A.x(q)
p.c.a(a)
p.h("2()").a(b)
if(q.ah(a)){s=q.j(0,a)
return s==null?p.y[1].a(s):s}r=b.$0()
q.C(0,a,r)
return r},
a4(a,b){var s=this
if(typeof b=="string")return s.ca(s.b,b)
else if(typeof b=="number"&&(b&0x3fffffff)===b)return s.ca(s.c,b)
else return s.fX(b)},
fX(a){var s,r,q,p,o=this,n=o.d
if(n==null)return null
s=o.bj(a)
r=n[s]
q=o.b0(r,a)
if(q<0)return null
p=r.splice(q,1)[0]
o.cb(p)
if(r.length===0)delete n[s]
return p.b},
a0(a,b){var s,r,q=this
A.x(q).h("~(1,2)").a(b)
s=q.e
r=q.r
while(s!=null){b.$2(s.a,s.b)
if(r!==q.r)throw A.f(A.ak(q))
s=s.c}},
cc(a,b,c){var s,r=A.x(this)
r.c.a(b)
r.y[1].a(c)
s=a[b]
if(s==null)a[b]=this.bz(b,c)
else s.b=c},
ca(a,b){var s
if(a==null)return null
s=a[b]
if(s==null)return null
this.cb(s)
delete a[b]
return s.b},
cu(){this.r=this.r+1&1073741823},
bz(a,b){var s=this,r=A.x(s),q=new A.hJ(r.c.a(a),r.y[1].a(b))
if(s.e==null)s.e=s.f=q
else{r=s.f
r.toString
q.d=r
s.f=r.c=q}++s.a
s.cu()
return q},
cb(a){var s=this,r=a.d,q=a.c
if(r==null)s.e=q
else r.c=q
if(q==null)s.f=r
else q.d=r;--s.a
s.cu()},
bj(a){return J.p(a)&1073741823},
cq(a,b){return a[this.bj(b)]},
b0(a,b){var s,r
if(a==null)return-1
s=a.length
for(r=0;r<s;++r)if(J.a4(a[r].a,b))return r
return-1},
k(a){return A.jE(this)},
by(){var s=Object.create(null)
s["<non-identifier-key>"]=s
delete s["<non-identifier-key>"]
return s},
$ijC:1}
A.hI.prototype={
$2(a,b){var s=this.a,r=A.x(s)
s.C(0,r.c.a(a),r.y[1].a(b))},
$S(){return A.x(this.a).h("~(1,2)")}}
A.hJ.prototype={}
A.W.prototype={
gq(a){return this.a.a},
gE(a){var s=this.a
return new A.dB(s,s.r,s.e,this.$ti.h("dB<1>"))}}
A.dB.prototype={
gB(){return this.d},
p(){var s,r=this,q=r.a
if(r.b!==q.r)throw A.f(A.ak(q))
s=r.c
if(s==null){r.d=null
return!1}else{r.d=s.a
r.c=s.c
return!0}},
$iE:1}
A.bx.prototype={
gq(a){return this.a.a},
gE(a){var s=this.a
return new A.dA(s,s.r,s.e,this.$ti.h("dA<1,2>"))}}
A.dA.prototype={
gB(){var s=this.d
s.toString
return s},
p(){var s,r=this,q=r.a
if(r.b!==q.r)throw A.f(A.ak(q))
s=r.c
if(s==null){r.d=null
return!1}else{r.d=new A.aq(s.a,s.b,r.$ti.h("aq<1,2>"))
r.c=s.c
return!0}},
$iE:1}
A.dx.prototype={
bj(a){return A.p1(a)&1073741823},
b0(a,b){var s,r
if(a==null)return-1
s=a.length
for(r=0;r<s;++r)if(J.a4(a[r].a,b))return r
return-1}}
A.jf.prototype={
$1(a){return this.a(a)},
$S:27}
A.jg.prototype={
$2(a,b){return this.a(a,b)},
$S:21}
A.jh.prototype={
$1(a){return this.a(A.q(a))},
$S:61}
A.Z.prototype={
gN(a){return A.bp(this.cr())},
cr(){return A.pb(this.$r,this.b9())},
k(a){return this.cM(!1)},
cM(a){var s,r,q,p,o,n=this.ef(),m=this.b9(),l=(a?"Record ":"")+"("
for(s=n.length,r="",q=0;q<s;++q,r=", "){l+=r
p=n[q]
if(typeof p=="string")l=l+p+": "
if(!(q<m.length))return A.b(m,q)
o=m[q]
l=a?l+A.ky(o):l+A.i(o)}l+=")"
return l.charCodeAt(0)==0?l:l},
ef(){var s,r=this.$s
while($.iD.length<=r)B.a.i($.iD,null)
s=$.iD[r]
if(s==null){s=this.e2()
B.a.C($.iD,r,s)}return s},
e2(){var s,r,q,p=this.$r,o=p.indexOf("("),n=p.substring(1,o),m=p.substring(o),l=m==="()"?0:m.replace(/[^,]/g,"").length+1,k=A.h(new Array(l),t.J)
for(s=0;s<l;++s)k[s]=s
if(n!==""){r=n.split(",")
s=r.length
for(q=l;s>0;){--q;--s
B.a.C(k,q,r[s])}}k=A.n2(k,!1,t.K)
k.$flags=3
return k}}
A.aQ.prototype={
b9(){return[this.a,this.b]},
n(a,b){if(b==null)return!1
return b instanceof A.aQ&&this.$s===b.$s&&J.a4(this.a,b.a)&&J.a4(this.b,b.b)},
gu(a){return A.G(this.$s,this.a,this.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)}}
A.cr.prototype={
b9(){return[this.a,this.b,this.c]},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.cr&&s.$s===b.$s&&J.a4(s.a,b.a)&&J.a4(s.b,b.b)&&J.a4(s.c,b.c)},
gu(a){var s=this
return A.G(s.$s,s.a,s.b,s.c,B.b,B.b,B.b,B.b,B.b,B.b,B.b)}}
A.bo.prototype={
b9(){return this.a},
n(a,b){if(b==null)return!1
return b instanceof A.bo&&this.$s===b.$s&&A.nN(this.a,b.a)},
gu(a){return A.G(this.$s,A.ah(this.a),B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)}}
A.c8.prototype={
k(a){return"RegExp/"+this.a+"/"+this.b.flags},
gcv(){var s=this,r=s.c
if(r!=null)return r
r=s.b
return s.c=A.jz(s.a,r.multiline,!r.ignoreCase,r.unicode,r.dotAll,"g")},
gel(){var s=this,r=s.d
if(r!=null)return r
r=s.b
return s.d=A.jz(s.a,r.multiline,!r.ignoreCase,r.unicode,r.dotAll,"y")},
e3(){var s,r=this.a
if(!B.c.I(r,"("))return!1
s=this.b.unicode?"u":""
return new RegExp("(?:)|"+r,s).exec("").length>1},
d7(a){var s=this.b.exec(a)
if(s==null)return null
return new A.d_(s)},
bH(a,b,c){var s=b.length
if(c>s)throw A.f(A.a8(c,0,s,null,null))
return new A.h1(this,b,c)},
bd(a,b){return this.bH(0,b,0)},
ee(a,b){var s,r=this.gcv()
if(r==null)r=A.ho(r)
r.lastIndex=b
s=r.exec(a)
if(s==null)return null
return new A.d_(s)},
ed(a,b){var s,r=this.gel()
if(r==null)r=A.ho(r)
r.lastIndex=b
s=r.exec(a)
if(s==null)return null
return new A.d_(s)},
bV(a,b,c){if(c<0||c>b.length)throw A.f(A.a8(c,0,b.length,null,null))
return this.ed(b,c)},
h_(a,b){return this.bV(0,b,0)},
$ihN:1,
$inb:1}
A.d_.prototype={
gbp(){return this.b.index},
gbi(){var s=this.b
return s.index+s[0].length},
aG(a){var s=this.b
if(!(a<s.length))return A.b(s,a)
return s[a]},
j(a,b){var s=this.b
if(!(b<s.length))return A.b(s,b)
return s[b]},
W(a){var s,r=this.b.groups
if(r!=null){s=r[a]
if(s!=null||a in r)return s}throw A.f(A.jv(a,"name","Not a capture group name"))},
$ibh:1,
$idY:1}
A.h1.prototype={
gE(a){return new A.er(this.a,this.b,this.c)}}
A.er.prototype={
gB(){var s=this.d
return s==null?t.lu.a(s):s},
p(){var s,r,q,p,o,n,m=this,l=m.b
if(l==null)return!1
s=m.c
r=l.length
if(s<=r){q=m.a
p=q.ee(l,s)
if(p!=null){m.d=p
o=p.gbi()
if(p.b.index===o){s=!1
if(q.b.unicode){q=m.c
n=q+1
if(n<r){if(!(q>=0&&q<r))return A.b(l,q)
q=l.charCodeAt(q)
if(q>=55296&&q<=56319){if(!(n>=0))return A.b(l,n)
s=l.charCodeAt(n)
s=s>=56320&&s<=57343}}}o=(s?o+1:o)+1}m.c=o
return!0}}m.b=m.d=null
return!1},
$iE:1}
A.ec.prototype={
gbi(){return this.a+this.c.length},
j(a,b){if(b!==0)throw A.f(A.jH(b,null))
return this.c},
aG(a){if(a!==0)A.Q(A.jH(a,null))
return this.c},
$ibh:1,
gbp(){return this.a}}
A.h9.prototype={
gE(a){return new A.ha(this.a,this.b,this.c)}}
A.ha.prototype={
p(){var s,r,q=this,p=q.c,o=q.b,n=o.length,m=q.a,l=m.length
if(p+n>l){q.d=null
return!1}s=m.indexOf(o,p)
if(s<0){q.c=l+1
q.d=null
return!1}r=s+n
q.d=new A.ec(s,o)
q.c=r===q.c?r+1:r
return!0},
gB(){var s=this.d
s.toString
return s},
$iE:1}
A.bX.prototype={
gN(a){return B.eH},
aO(a,b,c){A.iZ(a,b,c)
return c==null?new Uint8Array(a,b):new Uint8Array(a,b,c)},
cX(a){return this.aO(a,0,null)},
bg(a,b,c){A.iZ(a,b,c)
return c==null?new DataView(a,b):new DataView(a,b,c)},
cW(a){return this.bg(a,0,null)},
$iI:1,
$ibX:1}
A.cN.prototype={$icN:1}
A.dM.prototype={
gJ(a){if(((a.$flags|0)&2)!==0)return new A.iN(a.buffer)
else return a.buffer}}
A.iN.prototype={
aO(a,b,c){var s=A.ku(this.a,b,c)
s.$flags=3
return s},
cX(a){return this.aO(0,0,null)},
bg(a,b,c){var s=A.n3(this.a,b,c)
s.$flags=3
return s},
cW(a){return this.bg(0,0,null)}}
A.dG.prototype={
gN(a){return B.eI},
eh(a,b,c){return a.getUint32(b,c)},
$iI:1,
$ikg:1}
A.cO.prototype={
gq(a){return a.length},
$iaD:1}
A.dK.prototype={
j(a,b){A.bK(b,a,a.length)
return a[b]},
C(a,b,c){A.cu(c)
a.$flags&2&&A.V(a)
A.bK(b,a,a.length)
a[b]=c},
$it:1,
$ik:1,
$im:1}
A.dL.prototype={
C(a,b,c){A.ba(c)
a.$flags&2&&A.V(a)
A.bK(b,a,a.length)
a[b]=c},
$it:1,
$ik:1,
$im:1}
A.dH.prototype={
gN(a){return B.eJ},
$iI:1,
$ijw:1}
A.dI.prototype={
gN(a){return B.eK},
$iI:1,
$ijx:1}
A.fi.prototype={
gN(a){return B.eL},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1}
A.dJ.prototype={
gN(a){return B.eM},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1,
$ijy:1}
A.fj.prototype={
gN(a){return B.eN},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1}
A.fk.prototype={
gN(a){return B.eQ},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1,
$ijM:1}
A.fl.prototype={
gN(a){return B.eR},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1,
$ijN:1}
A.dN.prototype={
gN(a){return B.eS},
gq(a){return a.length},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1}
A.dO.prototype={
gN(a){return B.eT},
gq(a){return a.length},
j(a,b){A.bK(b,a,a.length)
return a[b]},
$iI:1,
$ifK:1}
A.ez.prototype={}
A.eA.prototype={}
A.eB.prototype={}
A.eC.prototype={}
A.b4.prototype={
h(a){return A.eO(v.typeUniverse,this,a)},
l(a){return A.kV(v.typeUniverse,this,a)}}
A.h5.prototype={}
A.hb.prototype={
k(a){return A.as(this.a,null)}}
A.h4.prototype={
k(a){return this.a}}
A.d5.prototype={}
A.ar.prototype={
gB(){var s=this.b
return s==null?this.$ti.c.a(s):s},
eH(a,b){var s,r,q
a=A.ba(a)
b=b
s=this.a
for(;;)try{r=s(this,a,b)
return r}catch(q){b=q
a=1}},
p(){var s,r,q,p,o=this,n=null,m=0
for(;;){s=o.d
if(s!=null)try{if(s.p()){o.b=s.gB()
return!0}else o.d=null}catch(r){n=r
m=1
o.d=null}q=o.eH(m,n)
if(1===q)return!0
if(0===q){o.b=null
p=o.e
if(p==null||p.length===0){o.a=A.kP
return!1}if(0>=p.length)return A.b(p,-1)
o.a=p.pop()
m=0
n=null
continue}if(2===q){m=0
n=null
continue}if(3===q){n=o.c
o.c=null
p=o.e
if(p==null||p.length===0){o.b=null
o.a=A.kP
throw n
return!1}if(0>=p.length)return A.b(p,-1)
o.a=p.pop()
m=1
continue}throw A.f(A.K("sync*"))}return!1},
hp(a){var s,r,q=this
if(a instanceof A.aR){s=a.a()
r=q.e
if(r==null)r=q.e=[]
B.a.i(r,q.a)
q.a=s
return 2}else{q.d=J.aj(a)
return 2}},
$iE:1}
A.aR.prototype={
gE(a){return new A.ar(this.a(),this.$ti.h("ar<1>"))}}
A.bI.prototype={
gE(a){var s=this,r=new A.cp(s,s.r,A.x(s).h("cp<1>"))
r.c=s.e
return r},
gq(a){return this.a},
I(a,b){var s,r
if(typeof b=="string"&&b!=="__proto__"){s=this.b
if(s==null)return!1
return t.nF.a(s[b])!=null}else{r=this.e4(b)
return r}},
e4(a){var s=this.d
if(s==null)return!1
return this.b8(s[this.b7(a)],a)>=0},
i(a,b){var s,r,q=this
A.x(q).c.a(b)
if(typeof b=="string"&&b!=="__proto__"){s=q.b
return q.cf(s==null?q.b=A.jQ():s,b)}else if(typeof b=="number"&&(b&1073741823)===b){r=q.c
return q.cf(r==null?q.c=A.jQ():r,b)}else return q.b5(b)},
b5(a){var s,r,q,p=this
A.x(p).c.a(a)
s=p.d
if(s==null)s=p.d=A.jQ()
r=p.b7(a)
q=s[r]
if(q==null)s[r]=[p.bs(a)]
else{if(p.b8(q,a)>=0)return!1
q.push(p.bs(a))}return!0},
a4(a,b){var s=this
if(typeof b=="string"&&b!=="__proto__")return s.cF(s.b,b)
else if(typeof b=="number"&&(b&1073741823)===b)return s.cF(s.c,b)
else return s.eD(b)},
eD(a){var s,r,q,p,o=this,n=o.d
if(n==null)return!1
s=o.b7(a)
r=n[s]
q=o.b8(r,a)
if(q<0)return!1
p=r.splice(q,1)[0]
if(0===r.length)delete n[s]
o.cN(p)
return!0},
cf(a,b){A.x(this).c.a(b)
if(t.nF.a(a[b])!=null)return!1
a[b]=this.bs(b)
return!0},
cF(a,b){var s
if(a==null)return!1
s=t.nF.a(a[b])
if(s==null)return!1
this.cN(s)
delete a[b]
return!0},
cg(){this.r=this.r+1&1073741823},
bs(a){var s,r=this,q=new A.h6(A.x(r).c.a(a))
if(r.e==null)r.e=r.f=q
else{s=r.f
s.toString
q.c=s
r.f=s.b=q}++r.a
r.cg()
return q},
cN(a){var s=this,r=a.c,q=a.b
if(r==null)s.e=q
else r.b=q
if(q==null)s.f=r
else q.c=r;--s.a
s.cg()},
b7(a){return J.p(a)&1073741823},
b8(a,b){var s,r
if(a==null)return-1
s=a.length
for(r=0;r<s;++r)if(J.a4(a[r].a,b))return r
return-1},
$ijD:1}
A.ex.prototype={
b7(a){return A.jm(a)&1073741823},
b8(a,b){var s,r,q
if(a==null)return-1
s=a.length
for(r=0;r<s;++r){q=a[r].a
if(q==null?b==null:q===b)return r}return-1}}
A.h6.prototype={}
A.cp.prototype={
gB(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s=this,r=s.c,q=s.a
if(s.b!==q.r)throw A.f(A.ak(q))
else if(r==null){s.d=null
return!1}else{s.d=s.$ti.h("1?").a(r.a)
s.c=r.b
return!0}},
$iE:1}
A.c.prototype={
gE(a){return new A.aE(a,this.gq(a),A.o(a).h("aE<c.E>"))},
R(a,b){return this.j(a,b)},
a0(a,b){var s,r
A.o(a).h("~(c.E)").a(b)
s=this.gq(a)
for(r=0;r<s;++r){b.$1(this.j(a,r))
if(s!==this.gq(a))throw A.f(A.ak(a))}},
gT(a){if(this.gq(a)===0)throw A.f(A.b_())
return this.j(a,0)},
gaH(a){if(this.gq(a)===0)throw A.f(A.b_())
if(this.gq(a)>1)throw A.f(A.km())
return this.j(a,0)},
bU(a,b,c){var s=A.o(a)
return new A.b1(a,s.l(c).h("1(c.E)").a(b),s.h("@<c.E>").l(c).h("b1<1,2>"))},
a2(a,b){return A.bk(a,b,null,A.o(a).h("c.E"))},
i(a,b){var s
A.o(a).h("c.E").a(b)
s=this.gq(a)
this.sq(a,s+1)
this.C(a,s,b)},
gdj(a){return new A.aG(a,A.o(a).h("aG<c.E>"))},
k(a){return A.hF(a,"[","]")},
$it:1,
$ik:1,
$im:1}
A.cM.prototype={
eQ(a){var s,r,q
A.x(this).h("k<aq<1,2>>").a(a)
for(s=J.aj(a.a),r=new A.cm(s,a.b,a.$ti.h("cm<1>"));r.p();){q=s.gB()
this.C(0,q.a,q.b)}},
gq(a){return this.a},
k(a){return A.jE(this)},
$iaN:1}
A.hL.prototype={
$2(a,b){var s,r=this.a
if(!r.a)this.b.a+=", "
r.a=!1
r=this.b
s=A.i(a)
r.a=(r.a+=s)+": "
s=A.i(b)
r.a+=s},
$S:77}
A.dC.prototype={
gE(a){var s=this
return new A.ey(s,s.c,s.d,s.b,s.$ti.h("ey<1>"))},
gbR(a){return this.b===this.c},
gq(a){return(this.c-this.b&this.a.length-1)>>>0},
gM(a){var s,r=this,q=r.b,p=r.c
if(q===p)throw A.f(A.b_())
q=r.a
s=q.length
p=(p-1&s-1)>>>0
if(!(p>=0&&p<s))return A.b(q,p)
p=q[p]
return p==null?r.$ti.c.a(p):p},
R(a,b){var s,r,q=this,p=q.gq(0)
if(0>b||b>=p)A.Q(A.f8(b,p,q,null,"index"))
p=q.a
s=p.length
r=(q.b+b&s-1)>>>0
if(!(r>=0&&r<s))return A.b(p,r)
r=p[r]
return r==null?q.$ti.c.a(r):r},
k(a){return A.hF(this,"{","}")},
di(a){var s,r,q=this,p=q.b,o=q.c
if(p===o)throw A.f(A.b_());++q.d
p=q.a
s=p.length
o=(o-1&s-1)>>>0
q.c=o
if(!(o>=0&&o<s))return A.b(p,o)
r=p[o]
if(r==null)r=q.$ti.c.a(r)
B.a.C(p,o,null)
return r},
b5(a){var s,r,q,p,o=this,n=o.$ti
n.c.a(a)
B.a.C(o.a,o.c,a)
s=o.c
r=o.a.length
s=(s+1&r-1)>>>0
o.c=s
if(o.b===s){q=A.hK(r*2,null,!1,n.h("1?"))
n=o.a
s=o.b
p=n.length-s
B.a.c6(q,0,p,n,s)
B.a.c6(q,p,p+o.b,o.a,0)
o.b=0
o.c=o.a.length
o.a=q}++o.d},
$in8:1}
A.ey.prototype={
gB(){var s=this.e
return s==null?this.$ti.c.a(s):s},
p(){var s,r,q=this,p=q.a
if(q.c!==p.d)A.Q(A.ak(p))
s=q.d
if(s===q.b){q.e=null
return!1}p=p.a
r=p.length
if(!(s<r))return A.b(p,s)
q.e=p[s]
q.d=(s+1&r-1)>>>0
return!0},
$iE:1}
A.bC.prototype={
k(a){return A.hF(this,"{","}")},
a2(a,b){return A.kC(this,b,A.x(this).c)},
R(a,b){var s,r
A.an(b,"index")
s=this.gE(this)
for(r=b;s.p();){if(r===0)return s.gB();--r}throw A.f(A.f8(b,b-r,this,null,"index"))},
$it:1,
$ik:1,
$ie7:1}
A.eK.prototype={}
A.iQ.prototype={
$0(){var s,r
try{s=new TextDecoder("utf-8",{fatal:true})
return s}catch(r){}return null},
$S:10}
A.iP.prototype={
$0(){var s,r
try{s=new TextDecoder("utf-8",{fatal:false})
return s}catch(r){}return null},
$S:10}
A.eV.prototype={
ap(a){var s,r,q,p=A.cS(0,null,a.length)
if(0===p)return new Uint8Array(0)
s=new A.iv()
r=s.fk(a,0,p)
r.toString
q=s.a
if(q<-1)A.Q(A.aY("Missing padding character",a,p))
if(q>0)A.Q(A.aY("Invalid length, must be multiple of four",a,p))
s.a=-1
return r}}
A.iv.prototype={
fk(a,b,c){var s,r=this,q=r.a
if(q<0){r.a=A.kI(a,b,c,q)
return null}if(b===c)return new Uint8Array(0)
s=A.nj(a,b,c,q)
r.a=A.nl(a,b,c,s,0,r.a)
return s}}
A.cE.prototype={}
A.fO.prototype={
ap(a){var s,r,q,p,o=a.length,n=A.cS(0,null,o)
if(n===0)return new Uint8Array(0)
s=n*3
r=new Uint8Array(s)
q=new A.iR(r)
if(q.eg(a,0,n)!==n){p=n-1
if(!(p>=0&&p<o))return A.b(a,p)
q.bE()}return new Uint8Array(r.subarray(0,A.o9(0,q.b,s)))}}
A.iR.prototype={
bE(){var s,r=this,q=r.c,p=r.b,o=r.b=p+1
q.$flags&2&&A.V(q)
s=q.length
if(!(p<s))return A.b(q,p)
q[p]=239
p=r.b=o+1
if(!(o<s))return A.b(q,o)
q[o]=191
r.b=p+1
if(!(p<s))return A.b(q,p)
q[p]=189},
eL(a,b){var s,r,q,p,o,n=this
if((b&64512)===56320){s=65536+((a&1023)<<10)|b&1023
r=n.c
q=n.b
p=n.b=q+1
r.$flags&2&&A.V(r)
o=r.length
if(!(q<o))return A.b(r,q)
r[q]=s>>>18|240
q=n.b=p+1
if(!(p<o))return A.b(r,p)
r[p]=s>>>12&63|128
p=n.b=q+1
if(!(q<o))return A.b(r,q)
r[q]=s>>>6&63|128
n.b=p+1
if(!(p<o))return A.b(r,p)
r[p]=s&63|128
return!0}else{n.bE()
return!1}},
eg(a,b,c){var s,r,q,p,o,n,m,l,k=this
if(b!==c){s=c-1
if(!(s>=0&&s<a.length))return A.b(a,s)
s=(a.charCodeAt(s)&64512)===55296}else s=!1
if(s)--c
for(s=k.c,r=s.$flags|0,q=s.length,p=a.length,o=b;o<c;++o){if(!(o<p))return A.b(a,o)
n=a.charCodeAt(o)
if(n<=127){m=k.b
if(m>=q)break
k.b=m+1
r&2&&A.V(s)
s[m]=n}else{m=n&64512
if(m===55296){if(k.b+4>q)break
m=o+1
if(!(m<p))return A.b(a,m)
if(k.eL(n,a.charCodeAt(m)))o=m}else if(m===56320){if(k.b+3>q)break
k.bE()}else if(n<=2047){m=k.b
l=m+1
if(l>=q)break
k.b=l
r&2&&A.V(s)
if(!(m<q))return A.b(s,m)
s[m]=n>>>6|192
k.b=l+1
s[l]=n&63|128}else{m=k.b
if(m+2>=q)break
l=k.b=m+1
r&2&&A.V(s)
if(!(m<q))return A.b(s,m)
s[m]=n>>>12|224
m=k.b=l+1
if(!(l<q))return A.b(s,l)
s[l]=n>>>6&63|128
k.b=m+1
if(!(m<q))return A.b(s,m)
s[m]=n&63|128}}}return o}}
A.fN.prototype={
ap(a){return new A.iO(this.a).e5(t.c.a(a),0,null,!0)}}
A.iO.prototype={
e5(a,b,c,d){var s,r,q,p,o,n,m,l=this
t.c.a(a)
s=A.cS(b,c,a.length)
if(b===s)return""
if(a instanceof Uint8Array){r=a
q=r
p=0}else{q=A.nZ(a,b,s)
s-=b
p=b
b=0}if(s-b>=15){o=l.a
n=A.nY(o,q,b,s)
if(n!=null){if(!o)return n
if(n.indexOf("\ufffd")<0)return n}}n=l.bt(q,b,s,!0)
o=l.b
if((o&1)!==0){m=A.o_(o)
l.b=0
throw A.f(A.aY(m,a,p+l.c))}return n},
bt(a,b,c,d){var s,r,q=this
if(c-b>1000){s=B.e.ag(b+c,2)
r=q.bt(a,b,s,!1)
if((q.b&1)!==0)return r
return r+q.bt(a,s,c,d)}return q.fm(a,b,c,d)},
fm(a,b,a0,a1){var s,r,q,p,o,n,m,l,k=this,j="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFFFFFFFFFFFFFFFFGGGGGGGGGGGGGGGGHHHHHHHHHHHHHHHHHHHHHHHHHHHIHHHJEEBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBKCCCCCCCCCCCCDCLONNNMEEEEEEEEEEE",i=" \x000:XECCCCCN:lDb \x000:XECCCCCNvlDb \x000:XECCCCCN:lDb AAAAA\x00\x00\x00\x00\x00AAAAA00000AAAAA:::::AAAAAGG000AAAAA00KKKAAAAAG::::AAAAA:IIIIAAAAA000\x800AAAAA\x00\x00\x00\x00 AAAAA",h=65533,g=k.b,f=k.c,e=new A.bj(""),d=b+1,c=a.length
if(!(b>=0&&b<c))return A.b(a,b)
s=a[b]
A:for(r=k.a;;){for(;;d=o){if(!(s>=0&&s<256))return A.b(j,s)
q=j.charCodeAt(s)&31
f=g<=32?s&61694>>>q:(s&63|f<<6)>>>0
p=g+q
if(!(p>=0&&p<144))return A.b(i,p)
g=i.charCodeAt(p)
if(g===0){p=A.bB(f)
e.a+=p
if(d===a0)break A
break}else if((g&1)!==0){if(r)switch(g){case 69:case 67:p=A.bB(h)
e.a+=p
break
case 65:p=A.bB(h)
e.a+=p;--d
break
default:p=A.bB(h)
e.a=(e.a+=p)+p
break}else{k.b=g
k.c=d-1
return""}g=0}if(d===a0)break A
o=d+1
if(!(d>=0&&d<c))return A.b(a,d)
s=a[d]}o=d+1
if(!(d>=0&&d<c))return A.b(a,d)
s=a[d]
if(s<128){for(;;){if(!(o<a0)){n=a0
break}m=o+1
if(!(o>=0&&o<c))return A.b(a,o)
s=a[o]
if(s>=128){n=m-1
o=m
break}o=m}if(n-d<20)for(l=d;l<n;++l){if(!(l<c))return A.b(a,l)
p=A.bB(a[l])
e.a+=p}else{p=A.nd(a,d,n)
e.a+=p}if(n===a0)break A
d=o}else d=o}if(a1&&g>32)if(r){c=A.bB(h)
e.a+=c}else{k.b=77
k.c=a0
return""}k.b=g
k.c=f
c=e.a
return c.charCodeAt(0)==0?c:c}}
A.iz.prototype={
k(a){return this.O()}}
A.R.prototype={}
A.eT.prototype={
k(a){var s=this.a
if(s!=null)return"Assertion failed: "+A.hB(s)
return"Assertion failed"}}
A.el.prototype={}
A.be.prototype={
gbx(){return"Invalid argument"+(!this.a?"(s)":"")},
gbw(){return""},
k(a){var s=this,r=s.c,q=r==null?"":" ("+r+")",p=s.d,o=p==null?"":": "+A.i(p),n=s.gbx()+q+o
if(!s.a)return n
return n+s.gbw()+": "+A.hB(s.gbQ())},
gbQ(){return this.b}}
A.dX.prototype={
gbQ(){return A.l0(this.b)},
gbx(){return"RangeError"},
gbw(){var s,r=this.e,q=this.f
if(r==null)s=q!=null?": Not less than or equal to "+A.i(q):""
else if(q==null)s=": Not greater than or equal to "+A.i(r)
else if(q>r)s=": Not in inclusive range "+A.i(r)+".."+A.i(q)
else s=q<r?": Valid value range is empty":": Only valid value is "+A.i(r)
return s}}
A.f7.prototype={
gbQ(){return A.ba(this.b)},
gbx(){return"RangeError"},
gbw(){if(A.ba(this.b)<0)return": index must not be negative"
var s=this.f
if(s===0)return": no indices are valid"
return": index should be less than "+s},
gq(a){return this.f}}
A.en.prototype={
k(a){return"Unsupported operation: "+this.a}}
A.fL.prototype={
k(a){var s=this.a
return s!=null?"UnimplementedError: "+s:"UnimplementedError"}}
A.cg.prototype={
k(a){return"Bad state: "+this.a}}
A.f0.prototype={
k(a){var s=this.a
if(s==null)return"Concurrent modification during iteration."
return"Concurrent modification during iteration: "+A.hB(s)+"."}}
A.dQ.prototype={
k(a){return"Out of Memory"},
$iR:1}
A.eb.prototype={
k(a){return"Stack Overflow"},
$iR:1}
A.iA.prototype={
k(a){return"Exception: "+this.a}}
A.bT.prototype={
k(a){var s,r,q,p,o,n,m,l,k,j,i,h=this.a,g=""!==h?"FormatException: "+h:"FormatException",f=this.c,e=this.b
if(typeof e=="string"){if(f!=null)s=f<0||f>e.length
else s=!1
if(s)f=null
if(f==null){if(e.length>78)e=B.c.G(e,0,75)+"..."
return g+"\n"+e}for(r=e.length,q=1,p=0,o=!1,n=0;n<f;++n){if(!(n<r))return A.b(e,n)
m=e.charCodeAt(n)
if(m===10){if(p!==n||!o)++q
p=n+1
o=!1}else if(m===13){++q
p=n+1
o=!0}}g=q>1?g+(" (at line "+q+", character "+(f-p+1)+")\n"):g+(" (at character "+(f+1)+")\n")
for(n=f;n<r;++n){if(!(n>=0))return A.b(e,n)
m=e.charCodeAt(n)
if(m===10||m===13){r=n
break}}l=""
if(r-p>78){k="..."
if(f-p<75){j=p+75
i=p}else{if(r-f<75){i=r-75
j=r
k=""}else{i=f-36
j=f+36}l="..."}}else{j=r
i=p
k=""}return g+l+B.c.G(e,i,j)+k+"\n"+B.c.au(" ",f-i+l.length)+"^\n"}else return f!=null?g+(" (at offset "+A.i(f)+")"):g}}
A.k.prototype={
bU(a,b,c){var s=A.x(this)
return A.kt(this,s.l(c).h("1(k.E)").a(b),s.h("k.E"),c)},
a0(a,b){var s
A.x(this).h("~(k.E)").a(b)
for(s=this.gE(this);s.p();)b.$1(s.gB())},
aC(a,b){var s,r,q=this.gE(this)
if(!q.p())return""
s=J.bO(q.gB())
if(!q.p())return s
if(b.length===0){r=s
do r+=J.bO(q.gB())
while(q.p())}else{r=s
do r=r+b+J.bO(q.gB())
while(q.p())}return r.charCodeAt(0)==0?r:r},
bT(a){return this.aC(0,"")},
c0(a,b){var s=A.x(this).h("k.E")
if(b)s=A.al(this,s)
else{s=A.al(this,s)
s.$flags=1
s=s}return s},
gq(a){var s,r=this.gE(this)
for(s=0;r.p();)++s
return s},
gbR(a){return!this.gE(this).p()},
a2(a,b){return A.kC(this,b,A.x(this).h("k.E"))},
gT(a){var s=this.gE(this)
if(!s.p())throw A.f(A.b_())
return s.gB()},
gaH(a){var s,r=this.gE(this)
if(!r.p())throw A.f(A.b_())
s=r.gB()
if(r.p())throw A.f(A.km())
return s},
R(a,b){var s,r
A.an(b,"index")
s=this.gE(this)
for(r=b;s.p();){if(r===0)return s.gB();--r}throw A.f(A.f8(b,b-r,this,null,"index"))},
k(a){return A.mS(this,"(",")")}}
A.aq.prototype={
k(a){return"MapEntry("+A.i(this.a)+": "+A.i(this.b)+")"}}
A.cc.prototype={
gu(a){return A.F.prototype.gu.call(this,0)},
k(a){return"null"}}
A.F.prototype={$iF:1,
n(a,b){return this===b},
gu(a){return A.cR(this)},
k(a){return"Instance of '"+A.ft(this)+"'"},
gN(a){return A.aJ(this)},
toString(){return this.k(this)}}
A.aO.prototype={
gE(a){return new A.fA(this.a)}}
A.fA.prototype={
gB(){return this.d},
p(){var s,r,q,p=this,o=p.b=p.c,n=p.a,m=n.length
if(o===m){p.d=-1
return!1}if(!(o<m))return A.b(n,o)
s=n.charCodeAt(o)
r=o+1
if((s&64512)===55296&&r<m){if(!(r<m))return A.b(n,r)
q=n.charCodeAt(r)
if((q&64512)===56320){p.c=r+1
p.d=A.oa(s,q)
return!0}}p.c=r
p.d=s
return!0},
$iE:1}
A.bj.prototype={
gq(a){return this.a.length},
hm(a){var s=A.i(a)
this.a+=s},
k(a){var s=this.a
return s.charCodeAt(0)==0?s:s}}
A.f2.prototype={}
A.fe.prototype={
d6(a,b){var s,r,q,p=this.$ti.h("m<1>?")
p.a(a)
p.a(b)
if(a===b)return!0
p=J.bb(a)
s=p.gq(a)
r=J.bb(b)
if(s!==r.gq(b))return!1
for(q=0;q<s;++q)if(!J.a4(p.j(a,q),r.j(b,q)))return!1
return!0},
d8(a){var s,r,q
this.$ti.h("m<1>?").a(a)
for(s=J.bb(a),r=0,q=0;q<s.gq(a);++q){r=r+J.p(s.j(a,q))&2147483647
r=r+(r<<10>>>0)&2147483647
r^=r>>>6}r=r+(r<<3>>>0)&2147483647
r^=r>>>11
return r+(r<<15>>>0)&2147483647}}
A.f1.prototype={}
A.hy.prototype={
$2(a,b){return A.cu(a)+A.cu(b)},
$S:53}
A.j7.prototype={
$1(a){var s=this.a
return s.c*(a/s.b+1)},
$S:54}
A.j5.prototype={
$1(a){var s,r=this.a
r.e=Math.max(r.e,Math.max(Math.abs(a.a),Math.abs(a.b)))
s=A.dU(r.d,a)
r.d=a
return s},
$S:55}
A.j6.prototype={
$1(a){var s=this.b.$1(a),r=this.a;++r.w
r.r+=s
if(r.a)r.f+=s},
$S:56}
A.ap.prototype={
k(a){return"SvgFormatException: "+this.a}}
A.iJ.prototype={
e8(){var s,r=this,q=r.at
if(q.length===0)return null
s=B.c.X(r.a,r.as)
return new A.eE(r.z.k(0)+s,q,r.Q.k(0)+s)},
cw(){var s,r,q=this,p=q.c
if(!p.p())return null
p=p.w
p===$&&A.a2()
if(p instanceof A.T){if(--q.ax<0)q.ay=!0}else if(p instanceof A.aP)q.d.aP(J.aC(p.e))
else if(p instanceof A.L){if(!p.r)++q.ax
q.e=A.o6(p)
s=J.aC(p.f)
r=q.e
q.d.aP(5+Math.max(s,r.gq(r)))
q.e1(p)}return p},
bb(){var s,r=this
for(;;){s=r.cw()
if(!(s instanceof A.L))return s
if(r.e.j(0,"display")!=="none"&&r.e.j(0,"visibility")!=="hidden"){A.l2(r.e.j(0,"transform"))
A.l2(r.e.j(0,"gradientTransform"))
return s}if(!s.r)r.bD()}},
hb(){var s,r,q=this
for(s=q.f;;){r=q.bb()
if(r==null)return
if(r instanceof A.T){if(s.length!==0&&B.a.gM(s).a===r.e){if(0>=s.length)return A.b(s,-1)
s.pop()}}else if(r instanceof A.bH)q.cE(r.gF())
else if(r instanceof A.aH)q.cE(r.e)
else if(r instanceof A.L)q.ez(r)}},
cE(a){var s,r,q,p=this,o=p.f
if(o.length===0)return
s=B.a.gM(o).a
if((s==="text"||s==="tspan")&&B.c.K(a).length!==0){A.l1("text"," "+B.c.K(a))
r=p.d
q=p.e
r.aP(5+q.gq(q))
o=B.a.gM(o)
q=A.fF("#text",B.at,p.e,0,a.length)
r.aP(q.gbA())
B.a.i(o.ay,q)}},
ez(a){var s,r,q,p,o,n,m,l=this,k="width",j="height",i="id",h=a.e,g=a.r
A:{if("svg"===h){s=l.aU(h,!1)
r=l.d
if(r.a==null){q=l.gcO()
if(q==null)q=new A.a_(l.cI(k),l.cI(j))
l.w=q.a
l.x=q.b
r.a=s
l.am(s)}break A}if("g"===h||"a"===h||"text"===h||"tspan"===h){if(!g)l.am(l.aU(h,!0))
break A}if("defs"===h){if(!g)l.am(l.aU(h,!1))
break A}if("symbol"===h||"mask"===h){l.am(l.aU(h,!1))
break A}if("pattern"===h){if(g)return
l.r.i(0,"url(#"+A.i(l.e.j(0,i))+")")
s=l.aU(h,!1)
if(l.e.j(0,k)==null||l.e.j(0,j)==null){r=l.gcO()
p=r==null?B.e_:r}else p=new A.a_(l.bC(k,l.w),l.bC(j,l.x))
s.ax=Math.abs(p.a*p.b)
l.am(s)
break A}if("use"===h){o=l.e.j(0,"href")
if(o==null||o.length===0)return
s=l.cn(h,B.z)
s.Q="url("+o+")"
if("#"+A.i(l.e.j(0,i))!==o)l.am(s)
l.b6(s)
break A}if("image"===h){n=l.e.j(0,"href")
if(n==null||!A.os(n))return
s=A.fF(h,B.as,l.e,B.e.ag(n.length*3,4),0)
l.d.aP(s.gbA())
l.y=l.y+A.oO(n)
l.am(s)
l.b6(s)
break A}if("filter"===h){if(!g)l.eA("url(#"+A.i(l.e.j(0,i))+")")
break A}if("linearGradient"===h||"radialGradient"===h){l.eB(g)
break A}if("clipPath"===h){l.ex("url(#"+A.i(l.e.j(0,i))+")")
break A}m=A.lg(h,l.e)
if(m!=null){s=l.co(h,B.H,m)
l.am(s)
l.b6(s)}else if(!g)l.bD()}},
gcO(){var s,r=this.e.j(0,"viewBox"),q=r==null?null:B.c.aI(r,$.mp())
if(q==null||q.length<4)return null
if(2>=q.length)return A.b(q,2)
r=A.d6(q[2])
if(r==null)r=0
if(3>=q.length)return A.b(q,3)
s=A.d6(q[3])
return new A.a_(r,s==null?0:s)},
bC(a,b){var s,r=this.e.j(0,a)
if(r==null)r=""
s=A.d6(r)
if(s==null)s=0
if(B.c.I(r,"%"))return s/100*b
return B.c.a3(r,"0.")?s*b:s},
cI(a){return this.bC(a,0)},
co(a,b,c){var s=this,r=s.e.j(0,"fill"),q=s.e.j(0,"stroke"),p=A.fF(a,b,s.e,0,c),o=s.r
if(o.I(0,r))o=r
else o=o.I(0,q)?q:null
p.x=o
p.y=s.e.j(0,"mask")
p.z=s.e.j(0,"clip-path")
s.d.aP(p.gbA())
return p},
cn(a,b){return this.co(a,b,0)},
aU(a,b){var s=this.cn(a,B.Q)
if(b)this.b6(s)
B.a.i(this.f,s)
return s},
b6(a){var s=this.f
if(s.length!==0)B.a.i(B.a.gM(s).ay,a)},
am(a){var s,r,q
if("url(#"+A.i(this.e.j(0,"id"))+")"!=="url(#)"){s="url(#"+A.i(this.e.j(0,"id"))+")"
r=this.d.b
q=r.j(0,s)
if(q==null){q=A.h([],t.Q)
r.C(0,s,q)
s=q}else s=q
B.a.i(s,a)}},
ex(a){var s,r,q,p,o,n,m=this,l=A.h([],t.Q)
for(s=m.d,r=1;r>0;){q=m.bb()
if(q==null)break
if(q instanceof A.T)--r
else if(q instanceof A.L){p=q.e
o=m.e
if(p==="use"){o=A.fF(p,B.z,o,0,0)
if((s.f+=2*o.as+B.e.ag(o.at,32))>1e6)A.Q(B.r)
o.Q="url("+A.i(m.e.j(0,"href"))+")"
B.a.i(l,o)}else{n=A.lg(p,o)
if(n!=null){o=A.fF(p,B.H,m.e,0,n)
if((s.f+=2*o.as+B.e.ag(o.at,32))>1e6)A.Q(B.r)
B.a.i(l,o)}}if(!q.r)++r}}t.F.a(l)
s=s.c
o=s.j(0,a)
if(o==null){o=A.h([],t.km)
s.C(0,a,o)
s=o}else s=o
B.a.i(s,l)},
eB(a){var s,r,q=this,p=new A.b5(a?q.e.j(0,"href"):null),o="url(#"+A.i(q.e.j(0,"id"))+")",n=q.d.d,m=n.j(0,o)
if(m==null){m=A.h([],t.lr)
n.C(0,o,m)
o=m}else o=m
J.bN(o,p)
s=a?0:1
while(s>0){r=q.bb()
if(r==null)break
if(r instanceof A.T)--s
else if(r instanceof A.L){if(++p.b>65535)throw A.f(B.el)
if(!r.r)++s}}},
eA(a){var s,r,q,p,o,n,m,l,k,j,i,h,g=this,f=A.D(t.N,t.ii),e=t.s,d=A.h([],e)
for(s=null,r=0,q=null,p=!0,o=1;o>0;){n=g.bb()
if(n==null)break
if(n instanceof A.T){--o
if(n.f$==null)n.an()
m=n.f$
m.toString
if(m==="feMerge"&&q!=null){f.C(0,q,new A.c1(d,B.A))
s=q
q=null}continue}if(!(n instanceof A.L))continue
if(n.f$==null)n.an()
m=n.f$
m.toString
l=g.e.j(0,"in")
k=l==null?s:l
if(k==null)k="SourceGraphic"
A:{if("feGaussianBlur"===m||"feOffset"===m||"feMerge"===m){j=g.e.j(0,"result")
if(j==null){i=r+1
j="implicit_result_"+r
r=i}if(m==="feMerge")if(n.r){f.C(0,j,new A.c1(B.y,B.A))
s=j}else{d=A.h([],e)
q=j}else if(m==="feOffset"||A.or(g.e)){f.C(0,j,new A.c1(A.h([k],e),B.A))
s=j}break A}if("feMergeNode"===m){if(q!=null)B.a.i(d,k)
break A}if(!n.r)g.bD()
p=!1
continue}if(!n.r)++o}if(!p||s==null)return
h=A.ob(f,s)
e=g.d.e
m=e.j(0,a)
if(h>(m==null?1:m))e.C(0,a,h)},
bD(){var s,r
for(s=1;s>0;){r=this.cw()
if(r==null)return
if(r instanceof A.T)--s
else if(r instanceof A.L&&!r.r)++s}},
e1(a){var s,r,q,p,o,n,m,l,k,j,i,h,g=this,f="stroke-dasharray",e="stroke-miterlimit",d=g.e.j(0,f),c=d==null
if(c&&g.e.j(0,e)==null)return
if(d==="none"){s=d
r=0}else{r=null
s=null
if(!c&&d.length!==0){q=A.h([],t.s)
for(p=B.c.aI(d,$.ma()),o=p.length,n=0;n<p.length;p.length===o||(0,A.z)(p),++n){m=p[n]
if(m.length!==0)q.push(m)}if(B.a.cU(q,new A.iK()))throw A.f(B.ep)
p=A.h([],t.n)
for(o=q.length,n=0;n<q.length;q.length===o||(0,A.z)(q),++n)p.push(g.ej(q[n]))
if(B.a.cU(p,new A.iL())){o=g.at
B.a.i(o,A.mK(p))
r=o.length
o=A.h([],t.J)
for(q=A.mO(q,0,t.N),l=J.aj(q.a),k=q.b,q=new A.c7(l,k,A.x(q).h("c7<1>"));q.p();){j=q.c
j=j>=0?new A.a_(k+j,l.gB()):A.Q(A.b_())
i=j.a
m=j.b
if(A.d6(m)!=null&&!B.c.aB(m,"%")){if(!(i>=0&&i<p.length))return A.b(p,i)
j=p[i]}else j="invalid"
o.push(j)}s=B.a.aC(o," ")}}}q=g.a
h=B.c.G(q,g.as,a.b$)
p=g.z
p.a+=h
o=t.N
l=A.kr([f,e],o)
k=A.D(o,o)
if(r!=null)k.C(0,e,A.i(r))
l=A.li(a,l,k).k(0)
p.a+=l
l=g.Q
l.a+=h
if(c){c=a.b$
c.toString
c=B.c.G(q,c,a.c$)}else{c=A.kr([f],o)
o=A.D(o,o)
if(s!=null)o.C(0,f,s)
c=A.li(a,c,o)}c=A.i(c)
l.a+=c
c=a.c$
c.toString
g.as=c},
ej(a){var s=A.d6(a)
if(s==null)s=0
if(B.c.I(a,"pt"))return s*1.3333333333333333
if(B.c.I(a,"em"))return s*this.b.b
return B.c.I(a,"ex")?s*this.b.c:s}}
A.iK.prototype={
$1(a){var s=A.d6(A.q(a))
return(s==null?0:s)<0},
$S:5}
A.iL.prototype={
$1(a){return A.cu(a)>0},
$S:76}
A.j4.prototype={
$1(a){return!this.a.I(0,B.c.K(B.a.gT(A.q(a).split(":"))))},
$S:5}
A.c1.prototype={}
A.et.prototype={
O(){return"_Count."+this.b}}
A.iX.prototype={
$2(a,b){var s,r
if(b.length>200){s=B.c.G(b,0,3).toLowerCase()
r=s==="rgb"||s==="hsl"}else r=!1
if(r)throw A.f(B.er)
if(a==="font-family")A.l1(a,b)
if(b!=="inherit")this.a.C(0,a,b)},
$S:11}
A.jp.prototype={
$0(){var s=this.a
s.b=s.b+B.f.bM(s.a*s.d/s.c)
s.a=0
s.e=!1},
$S:78}
A.j1.prototype={
$1(a){var s=A.d6(A.q(a))
return(s==null?-1:s)>=0},
$S:5}
A.ci.prototype={
O(){return"SvgKind."+this.b}}
A.bl.prototype={
gbA(){return 2*this.as+B.e.ag(this.at,32)}}
A.iY.prototype={
$2(a,b){var s
A.q(a)
A.q(b)
if(a!=="d"&&a!=="points"&&a!=="href"){s=this.a
s.a=s.a+b.length}},
$S:11}
A.b5.prototype={}
A.i_.prototype={
aP(a){if((this.f+=a)>1e6)throw A.f(B.r)}}
A.c0.prototype={
O(){return"_Part."+this.b}}
A.bJ.prototype={
dc(a,b){var s=this,r=b==null?s.r:b
return new A.bJ(a,s.b,s.c,s.d,s.e,s.f,r,s.w,null)},
h1(a){return this.dc(a,null)}}
A.hd.prototype={
ci(a){if((this.b-=a)<0)throw A.f(B.r)},
he(a){var s,r,q,p,o,n,m,l,k=this,j=k.r
B.a.i(j,new A.bJ(B.K,a,0,0,0,1,1,"",null))
for(s=k.f,r=k.w,q=k.a.c;p=j.length,p!==0;){if(0>=p)return A.b(j,-1)
o=j.pop()
switch(o.a.a){case 0:k.cm(o,o.b.x,B.f9)
break
case 1:k.cm(o,o.b.y,B.fa)
break
case 2:n=o.r
m=o.b.z
if(m!=null){l=r.j(0,m)
if(l==null){p=q.j(0,m)
l=k.ey(p==null?B.dz:p)
r.C(0,m,l)}p=o.f
if((k.b-=p+l.b*(p+n))<0)A.Q(B.r)
p=l.a
if(p>1)n*=p}B.a.i(j,o.dc(B.K,n))
break
case 3:k.eb(o)
break
case 4:s.a4(0,o.x)
break}if(k.d>1000)return}},
bv(a){var s=this.a.b.j(0,a)
if(s==null)s=B.dA
if(s.length>1)this.e=!0
return s},
cp(a,b){var s,r=this
if(!r.e)++r.d
s=new A.a_(a.a,b)
if(!r.f.i(0,s))return!1
B.a.i(r.r,new A.bJ(B.fb,a.b,0,0,0,1,1,null,s))
return!0},
cm(a,b,c){var s,r,q,p,o,n,m,l,k=this
if(b!=null){s=a.f
r=a.r
k.ci(s+4*r)
if(k.cp(a,b))for(q=k.bv(b),p=q.length,o=k.r,n=a.a===B.aC,m=0;m<q.length;q.length===p||(0,A.z)(q),++m){l=q[m]
if(n)k.c=k.c+r*l.ax
B.a.i(o,new A.bJ(B.K,l,0,0,0,s,r,null,null))}}B.a.i(k.r,a.h1(c))},
eb(a){var s,r,q,p,o,n,m,l,k,j=this,i=null,h=a.b,g=h.b,f=g===B.z?i:h.r,e=a.w
if(e==null)e=f
s=j.a.e.j(0,e)
if(s==null)s=1
r=a.e+j.cK(h.e)+j.cK(h.f)
q=a.f*s
p=a.r*s
o=a.d+h.d
e=h.c
n=h.as
j.ci(q*(5+B.e.ag(a.c+e,8)+B.e.ag(o,16)+n)+p*(1+n+r+B.e.ag(h.at,32)))
A:{if(B.H===g||B.as===g||B.at===g)return
if(B.z===g){g=h.Q
g.toString
if(j.cp(a,g))for(g=j.bv(g),n=g.length,m=j.r,l=h.r,k=0;k<g.length;g.length===n||(0,A.z)(g),++k)B.a.i(m,new A.bJ(B.K,g[k],e,o,r,q,p,l,i))
break A}if(B.Q===g)for(g=h.ay,n=A.U(g).h("aG<1>"),g=new A.aG(g,n),g=new A.aE(g,g.gq(0),n.h("aE<X.E>")),m=j.r,n=n.h("X.E");g.p();){l=g.d
B.a.i(m,new A.bJ(B.aC,l==null?n.a(l):l,e,o,r,q,p,i,i))}}},
ey(a){var s,r,q,p,o
t.m0.a(a)
for(s=A.U(a),r=s.h("b1<1,+paths,work(e,e)>"),s=new A.b1(a,s.h("+paths,work(e,e)(1)").a(this.gev()),r),s=new A.aE(s,s.gq(0),r.h("aE<X.E>")),r=r.h("X.E"),q=0,p=0;s.p();){o=s.d
if(o==null)o=r.a(o)
q+=o.b
if(q>this.b)throw A.f(B.r)
p=Math.max(p,o.a)}return new A.d2(p,q)},
ew(a){var s,r,q,p,o,n,m,l,k,j=A.by(t.N),i=A.al(J.mx(t.F.a(a)),t.K)
for(s=0,r=0,q=null,p=0;i.length!==0;){if(0<0||0>=i.length)return A.b(i,-1)
o=i.pop()
if(!(o instanceof A.bl)){j.a4(0,o)
continue}s+=1+o.as
if(s>this.b)throw A.f(B.r)
A:{n=o.b
if(B.H===n){m=o.w
if(m!==q){++r
q=m}break A}if(B.z===n){l=o.Q
l.toString
if(!this.e){++p
k=p>1000}else k=!1
if(k)break A
if(j.i(0,l)){B.a.i(i,l)
B.a.m(i,this.bv(l))}break A}if(B.Q===n){l=o.ay
B.a.m(i,new A.aG(l,A.U(l).h("aG<1>")))
break A}}}return new A.d2(r,s)},
cK(a){var s=this.geK().j(0,a)
return s==null?0:s},
geK(){var s,r=this,q=r.x
if(q===$){s=new A.iU(r).$0()
r.x!==$&&A.hs()
r.x=s
q=s}return q}}
A.iU.prototype={
$0(){var s,r,q,p,o,n,m,l,k,j,i,h,g,f=A.h([],t.bH)
for(s=this.a.a.d,s=new A.bx(s,A.x(s).h("bx<1,2>")).gE(0);s.p();){r=s.d
q=r.a
for(r=J.aj(r.b);r.p();)f.push(new A.a_(q,r.gB()))}B.a.c7(f,new A.iT())
p=A.D(t.N,t.bF)
for(s=f.length,r=t.s,o=0;n=f.length,o<n;f.length===s||(0,A.z)(f),++o){n=f[o]
m=n.b.a
if(m!=null){l="url("+m+")"
k=p.j(0,l)
if(k==null){k=A.h([],r)
p.C(0,l,k)
l=k}else l=k
B.a.i(l,n.a)}}j=A.D(t.w,t.S)
for(o=0;o<f.length;f.length===n||(0,A.z)(f),++o){s=f[o]
i=s.b
h=A.h([s.a],r)
while(s=h.length,s!==0){if(0>=s)return A.b(h,-1)
g=h.pop()
if(j.ah(g))continue
j.C(0,g,i.b)
s=p.j(0,g)
B.a.m(h,s==null?B.y:s)}}return j},
$S:80}
A.iT.prototype={
$2(a,b){var s=t.l7
s.a(a)
return s.a(b).b.b-a.b.b},
$S:16}
A.jk.prototype={
$1(a){var s,r,q,p,o,n,m,l,k,j,i,h=null,g=null,f=A.kZ(a).data
f.toString
t.dM.a(f)
n=t.f.b(f)?f:new A.di(f,A.U(f).h("di<1,F>"))
f=J.bb(n)
m=f.gq(n)===4
l=h
k=h
j=h
if(m){g=f.j(n,0)
l=f.j(n,1)
k=f.j(n,2)
j=f.j(n,3)}if(!m)throw A.f(A.K("Pattern matching error"))
l=A.ba(A.cu(l))
A.cu(k)
A.cu(j)
s=new A.eh(new A.d(l),k,j)
try{f=t.eb
m=this.a
r=A.p0(A.ku(f.a(g),0,h),s,new A.jj(m))
q=f.a(B.l.gJ(new Uint8Array(A.bL(r))))
m.postMessage(q,A.h([q],t.kG))}catch(i){f=A.js(i)
if(f instanceof A.ap){p=f
this.a.postMessage(p.a)}else{o=f
this.a.postMessage(A.i(o))}}},
$S:17}
A.jj.prototype={
$1(a){return this.a.postMessage(A.h([a.a,a.b],t.n))},
$S:18}
A.H.prototype={
c2(a,b){return new A.H(this.a+b.a,this.b+b.b)},
b4(a,b){return new A.H(this.a-b.a,this.b-b.b)},
au(a,b){return new A.H(this.a*b,this.b*b)},
k(a){return"PathOffset{"+A.i(this.a)+","+A.i(this.b)+"}"},
n(a,b){if(b==null)return!1
return b instanceof A.H&&b.a===this.a&&b.b===this.b},
gu(a){return((391^B.f.gu(this.a))*23^B.f.gu(this.b))>>>0}}
A.i1.prototype={
aW(){var s,r,q,p,o,n,m=this
for(s=m.a,r=s.length,q=m.d;;){p=m.c
if(p>=q)return-1
if(!(p>=0&&p<r))return A.b(s,p)
o=s.charCodeAt(p)
if(o<=32)n=o===32||o===10||o===9||o===13||o===12
else n=!1
if(!n)return o
m.c=p+1}},
cJ(){if(this.aW()===44){++this.c
this.aW()}},
ek(a,b){var s
if(!(a>=48&&a<=57||a===43||a===45||a===46)||this.b===B.R)return b
s=this.b
if(s===B.W)return B.au
if(s===B.X)return B.av
return s},
aa(){var s,r=this,q=r.c
if(q>=r.d)return-1
s=r.a
r.c=q+1
if(!(q>=0&&q<s.length))return A.b(s,q)
return s.charCodeAt(q)},
U(){var s,r,q,p,o,n,m,l,k,j,i=this,h="Numeric overflow"
i.aW()
s=i.aa()
r=1
if(s===43)s=i.aa()
else if(s===45){s=i.aa()
r=-1}if((s<48||s>57)&&s!==46)throw A.f(A.K("First character of a number must be one of [0-9+-.]."))
q=0
for(;;){if(!(48<=s&&s<=57))break
q=q*10+(s-48)
s=i.aa()}if(!(-17976931348623157e292<=q&&q<=17976931348623157e292))throw A.f(A.K(h))
p=0
if(s===46){s=i.aa()
if(s<48||s>57)throw A.f(A.K("There must be at least one digit following the ."))
o=1
for(;;){if(!(48<=s&&s<=57))break
o*=0.1
p+=(s-48)*o
s=i.aa()}}n=(q+p)*r
m=i.c
l=!1
if(m<i.d)if(s===101||s===69){l=i.a
if(!(m>=0&&m<l.length))return A.b(l,m)
m=l.charCodeAt(m)!==120&&l.charCodeAt(m)!==109}else m=l
else m=l
if(m){s=i.aa()
if(s===43){s=i.aa()
k=!1}else{k=s===45
if(k)s=i.aa()}if(s<48||s>57)throw A.f(A.K("Missing exponent"))
j=0
for(;;){if(!(s>=48&&s<=57))break
j=j*10+(s-48)
s=i.aa()}if(k)j=-j
if(!(-37<=j&&j<=38))throw A.f(A.K("Invalid exponent "+j))
if(j!==0)n*=Math.pow(10,j)}if(!(-17976931348623157e292<=n&&n<=17976931348623157e292))throw A.f(A.K(h))
if(s!==-1){--i.c
i.cJ()}return n},
cz(){var s,r,q=this,p=q.c
if(p>=q.d)throw A.f(A.K("Expected more data"))
s=q.a
q.c=p+1
if(!(p>=0&&p<s.length))return A.b(s,p)
r=s.charCodeAt(p)
q.cJ()
if(r===48)return!1
else if(r===49)return!0
else throw A.f(A.K("Invalid flag value"))},
df(){return new A.aR(this.h6(),t.lA)},
h6(){var s=this
return function(){var r=0,q=1,p=[],o
return function $async$df(a,b,c){if(b===1){p.push(c)
r=q}for(;;)switch(r){case 0:o=s.d
case 2:if(!(s.c<o)){r=3
break}r=4
return a.b=s.h5(),1
case 4:r=2
break
case 3:return 0
case 1:return a.c=p.at(-1),3}}}},
h5(){var s,r,q,p=this,o=A.n6(),n=p.a,m=p.c
if(!(m>=0&&m<n.length))return A.b(n,m)
s=n.charCodeAt(m)
r=B.dD.j(0,s)
if(r==null)r=B.t
if(p.b===B.t){if(r!==B.X&&r!==B.W)throw A.f(A.K("Expected to find moveTo command"));++p.c}else if(r===B.t){r=p.ek(s,r)
if(r===B.t)throw A.f(A.K("Expected a path command"))}else ++p.c
o.a=p.b=r
switch(r.a){case 7:case 6:q=1
break
case 17:case 16:q=2
break
case 3:case 2:case 5:case 4:case 19:case 18:q=3
break
case 13:case 12:q=4
break
case 15:case 14:q=5
break
case 1:q=6
break
case 9:case 8:q=7
break
case 11:case 10:q=8
break
case 0:q=9
break
default:q=null
break}if(q)A:for(;;)switch(q){case 1:o.c=new A.H(p.U(),p.U())
q=2
continue A
case 2:o.d=new A.H(p.U(),p.U())
q=3
continue A
case 3:o.b=new A.H(p.U(),p.U())
break A
case 4:o.b=new A.H(p.U(),o.b.b)
break A
case 5:o.b=new A.H(o.b.a,p.U())
break A
case 6:p.aW()
break A
case 7:o.c=new A.H(p.U(),p.U())
o.b=new A.H(p.U(),p.U())
break A
case 8:o.c=new A.H(p.U(),p.U())
o.d=new A.H(p.U(),o.d.b)
o.f=p.cz()
o.e=p.cz()
o.b=new A.H(p.U(),p.U())
break A
case 9:throw A.f(A.K("Unknown segment command"))}return o}}
A.fr.prototype={
k(a){var s=this
return"PathSegmentData{"+s.a.k(0)+" "+s.b.k(0)+" "+s.c.k(0)+" "+s.d.k(0)+" "+s.e+" "+s.f+"}"}}
A.i0.prototype={
fK(a,b){var s,r,q,p,o,n,m,l=this
switch(a.a.a){case 9:s=1
break
case 7:s=2
break
case 17:s=3
break
case 3:case 5:case 13:case 15:case 19:case 11:s=4
break
case 12:s=5
break
case 14:s=6
break
case 1:s=7
break
default:s=8
break}A:for(;;)switch(s){case 1:r=a.c
q=l.a
p=q.a
q=q.b
a.c=new A.H(r.a+p,r.b+q)
r=a.b
a.b=new A.H(r.a+p,r.b+q)
break A
case 2:r=a.c
q=l.a
a.c=new A.H(r.a+q.a,r.b+q.b)
s=3
continue A
case 3:r=a.d
q=l.a
a.d=new A.H(r.a+q.a,r.b+q.b)
s=4
continue A
case 4:r=a.b
q=l.a
a.b=new A.H(r.a+q.a,r.b+q.b)
break A
case 5:a.b=new A.H(a.b.a,l.a.b)
break A
case 6:a.b=new A.H(l.a.a,a.b.b)
break A
case 7:a.b=l.b
break A
case 8:break A}switch(a.a.a){case 3:case 2:s=1
break
case 5:case 4:case 13:case 12:case 15:case 14:s=2
break
case 1:s=3
break
case 17:case 16:s=4
break
case 7:case 6:s=5
break
case 19:case 18:s=6
break
case 9:case 8:s=7
break
case 11:case 10:s=8
break
default:s=9
break}B:for(;;)switch(s){case 1:r=l.b=a.b
B.a.i(b.a,new A.ax(r.a,r.b,B.q))
break B
case 2:r=a.b
B.a.i(b.a,new A.ab(r.a,r.b,B.j))
break B
case 3:B.a.i(b.a,B.D)
break B
case 4:r=l.d
r=r===B.Y||r===B.Z||r===B.S||r===B.T
q=l.a
if(!r)a.c=q
else{r=l.c
a.c=new A.H(2*q.a-r.a,2*q.b-r.b)}s=5
continue B
case 5:r=l.c=a.d
q=a.c
p=a.b
B.a.i(b.a,new A.a6(q.a,q.b,r.a,r.b,p.a,p.b,B.i))
break B
case 6:r=l.d
r=r===B.a_||r===B.a0||r===B.U||r===B.V
q=l.a
if(!r)a.c=q
else{r=l.c
a.c=new A.H(2*q.a-r.a,2*q.b-r.b)}s=7
continue B
case 7:r=l.c=a.c
q=l.a
p=2*r.a
o=(q.a+p)*0.3333333333333333
r=2*r.b
q=(q.b+r)*0.3333333333333333
a.c=new A.H(o,q)
n=a.b
m=n.a
p=(m+p)*0.3333333333333333
n=n.b
r=(n+r)*0.3333333333333333
a.d=new A.H(p,r)
B.a.i(b.a,new A.a6(o,q,p,r,m,n,B.i))
break B
case 8:if(!l.e9(l.a,a,b)){r=a.b
B.a.i(b.a,new A.ab(r.a,r.b,B.j))}break B
case 9:throw A.f(A.K("Invalid command type in path"))}r=a.b
l.a=r
q=a.a
if(!A.po(q)&&!A.pr(q))l.c=r
l.d=q},
e9(b2,b3,b4){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8=this,a9=b3.c,b0=Math.abs(a9.a),b1=Math.abs(a9.b)
if(b0===0||b1===0)return!1
a9=b3.b
if(a9.n(0,b2))return!1
s=b3.d.a*0.017453292519943295
r=b2.b4(0,a9).au(0,0.5)
a9=new Float32Array(16)
q=new A.fh(a9)
a9[0]=1
a9[5]=1
a9[10]=1
a9[15]=1
a9=-s
q.bZ(a9)
p=a8.aL(q,new A.H(r.a,r.b))
o=p.a
n=p.b
m=o*o/(b0*b0)+n*n/(b1*b1)
if(m>1){b0*=Math.sqrt(m)
b1*=Math.sqrt(m)}q.c5()
o=1/b0
q.c3(o,1/b1,o,1)
q.bZ(a9)
l=a8.aL(q,b2)
k=a8.aL(q,b3.b)
j=k.b4(0,l)
a9=j.a
o=j.b
i=Math.sqrt(Math.max(1/(a9*a9+o*o)-0.25,0))
if(!isFinite(i))i=0
j=j.au(0,b3.e===b3.f?-i:i)
a9=l.c2(0,k).au(0,0.5)
o=a9.a+-j.b
a9=a9.b+j.a
h=new A.H(o,a9)
l=l.b4(0,h)
g=Math.atan2(l.b,l.a)
k=k.b4(0,h)
f=Math.atan2(k.b,k.a)-g
if(f<0&&b3.e)f+=6.283185307179586
else if(f>0&&!b3.e)f-=6.283185307179586
q.c5()
q.bZ(s)
q.c3(b0,b1,b0,1)
e=B.f.bM(Math.abs(f/1.5717963267948964))
for(n=b4.a,d=0;d<e;){c=g+d*f/e;++d
b=g+d*f/e
a=1.3333333333333333*Math.tan(0.25*(b-c))
if(!isFinite(a))return!1
a0=Math.sin(c)
a1=Math.cos(c)
a2=Math.sin(b)
a3=Math.cos(b)
a4=a3+o
a5=a2+a9
a6=a8.aL(q,new A.H(a1-a*a0+o,a0+a*a1+a9))
a7=a8.aL(q,new A.H(a4+a*a2,a5+-a*a3))
a5=a8.aL(q,new A.H(a4,a5))
B.a.i(n,new A.a6(a6.a,a6.b,a7.a,a7.b,a5.a,a5.b,B.i))}return!0},
aL(a,b){var s=a.a,r=b.a,q=b.b
return new A.H(s[0]*r+s[4]*q+s[12],s[1]*r+s[5]*q+s[13])}}
A.Y.prototype={
O(){return"SvgPathSegType."+this.b}}
A.bf.prototype={
dn(){var s=A.ks(this.a,this.b)
return""+s.b+":"+s.a},
k(a){return A.aJ(this).k(0)+"["+this.dn()+"]"}}
A.fo.prototype={
k(a){var s=this.a
return A.aJ(this).k(0)+"["+s.dn()+"]: "+s.e},
$ibT:1}
A.l.prototype={
t(a,b){var s=this.A(new A.bf(a,b))
return s instanceof A.u?-1:s.b},
gab(){return B.dy},
a5(a,b){},
k(a){return A.aJ(this).k(0)}}
A.e0.prototype={}
A.B.prototype={
k(a){return this.c8(0)+": "+A.i(this.e)},
gF(){return this.e}}
A.u.prototype={
gF(){return A.Q(A.n4(this))},
k(a){return this.c8(0)+": "+this.e}}
A.n.prototype={
A(a){return A.oW()},
n(a,b){var s,r=this
if(b==null)return!1
if(r===b)return!0
if(!(b instanceof A.n)||A.aJ(b)!==A.aJ(r))return!1
s=J.a4(r.a,b.a)
if(!s)return!1
for(s=r.b;!1;){if(0>=0)return A.b(s,0)
return!1}return!0},
gu(a){var s,r,q,p=A.G(A.aJ(this),this.a,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)
for(s=this.b,r=0;!1;++r){q=s[r]
p=A.G(p,q,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)}return p},
k(a){var s=A.aJ(this).k(0),r=A.i(this.a)
return s+"("+r+")"},
$ihV:1}
A.bS.prototype={
A(a){var s,r=a.a,q=a.b,p=this.a.t(r,q)
if(p<0)return new A.u(this.b,r,q)
s=B.c.G(r,q,p)
return new A.B(s,r,p,t.y)},
t(a,b){return this.a.t(a,b)},
k(a){var s=this.aK(0)
return s+"["+this.b+"]"}}
A.dD.prototype={
A(a){var s,r,q=this.a.A(a)
if(q instanceof A.u)return q
s=this.$ti
r=s.y[1].a(this.b.$1(q.gF()))
return new A.B(r,q.a,q.b,s.h("B<2>"))},
t(a,b){var s=this.a.t(a,b)
return s}}
A.j_.prototype={
$1(a){var s,r,q
A.q(a)
s=this.a
r=s?new A.aO(a):new A.aL(a)
q=r.gaH(r)
r=s?new A.aO(a):new A.aL(a)
return new A.S(q,r.gaH(r))},
$S:19}
A.j0.prototype={
$3(a,b,c){var s,r,q
A.q(a)
A.q(b)
A.q(c)
s=this.a
r=s?new A.aO(a):new A.aL(a)
q=r.gaH(r)
r=s?new A.aO(c):new A.aL(c)
return new A.S(q,r.gaH(r))},
$S:20}
A.aV.prototype={
k(a){return A.aJ(this).k(0)}}
A.e8.prototype={
a1(a){return this.a===a},
k(a){return this.aJ(0)+"("+this.a+")"}}
A.bv.prototype={
a1(a){return this.a},
k(a){return this.aJ(0)+"("+this.a+")"}}
A.ff.prototype={
dZ(a){var s,r,q,p,o,n,m,l,k,j,i
for(s=a.length,r=this.a,q=this.c,p=q.length,o=q.$flags|0,n=0;n<s;++n){m=a[n]
for(l=m.a-r,k=m.b-r;l<=k;++l){j=B.e.Y(l,5)
if(!(j<p))return A.b(q,j)
i=q[j]
o&2&&A.V(q)
q[j]=(i|1<<(l&31))>>>0}}},
a1(a){var s=this.a,r=!1
if(s<=a)if(a<=this.b){s=a-s
s=(this.c[B.e.Y(s,5)]&1<<(s&31))>>>0!==0}else s=r
else s=r
return s},
k(a){var s=this
return s.aJ(0)+"("+s.a+", "+s.b+", "+A.i(s.c)+")"}}
A.fm.prototype={
a1(a){return!this.a.a1(a)},
k(a){return this.aJ(0)+"("+this.a.k(0)+")"}}
A.S.prototype={
a1(a){return this.a<=a&&a<=this.b},
k(a){return this.aJ(0)+"("+this.a+", "+this.b+")"}}
A.fu.prototype={
e_(a){var s,r,q,p,o,n,m,l
for(s=a.length,r=this.a,q=r.$flags|0,p=0,o=0;o<s;++o){n=a[o]
m=p+1
q&2&&A.V(r)
l=r.length
if(!(p<l))return A.b(r,p)
r[p]=n.a
p=m+1
if(!(m<l))return A.b(r,m)
r[m]=n.b}},
a1(a){var s,r,q,p=this.a,o=p.length-2
for(s=0;s<=o;){r=(s+B.e.Y(o-s,1)&4294967294)>>>0
q=p[r]
if(q<=a&&a<=p[r+1])return!0
else if(a<q)o=r-2
else s=r+2}return!1},
k(a){return this.aJ(0)+"("+A.i(this.a)+")"}}
A.fS.prototype={
a1(a){if(a<256)switch(a){case 9:case 10:case 11:case 12:case 13:case 32:case 133:case 160:return!0
default:return!1}switch(a){case 5760:case 8192:case 8193:case 8194:case 8195:case 8196:case 8197:case 8198:case 8199:case 8200:case 8201:case 8202:case 8232:case 8233:case 8239:case 8287:case 12288:case 65279:return!0
default:return!1}}}
A.jr.prototype={
$1(a){var s
A.ba(a)
s=B.dG.j(0,a)
if(s!=null)return s
if(a<32)return"\\x"+B.c.dd(B.e.c1(a,16),2,"0")
return A.bB(a)},
$S:12}
A.jo.prototype={
$1(a){A.ba(a)
return new A.S(a,a)},
$S:22}
A.jn.prototype={
$2(a,b){var s,r=t.d
r.a(a)
r.a(b)
r=a.a
s=b.a
return r!==s?r-s:a.b-b.b},
$S:23}
A.dj.prototype={
A(a){var s,r,q,p,o=this.a,n=o[0].A(a)
if(!(n instanceof A.u))return n
for(s=o.length,r=this.b,q=n,p=1;p<s;++p){n=o[p].A(a)
if(!(n instanceof A.u))return n
q=r.$2(q,n)}return q},
t(a,b){var s,r,q,p
for(s=this.a,r=s.length,q=-1,p=0;p<r;++p){q=s[p].t(a,b)
if(q>=0)return q}return q}}
A.a7.prototype={
gab(){return A.h([this.a],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=A.x(s).h("l<a7.T>").a(b)}}
A.e2.prototype={
A(a){var s,r,q=this.a.A(a)
if(q instanceof A.u)return q
s=this.b.A(q)
if(s instanceof A.u)return s
r=this.$ti
q=r.h("+(1,2)").a(new A.a_(q.gF(),s.gF()))
return new A.B(q,s.a,s.b,r.h("B<+(1,2)>"))},
t(a,b){b=this.a.t(a,b)
if(b<0)return-1
b=this.b.t(a,b)
if(b<0)return-1
return b},
gab(){return A.h([this.a,this.b],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=s.$ti.h("l<1>").a(b)
if(s.b.n(0,a))s.b=s.$ti.h("l<2>").a(b)}}
A.hP.prototype={
$1(a){this.b.h("@<0>").l(this.c).h("+(1,2)").a(a)
return this.a.$2(a.a,a.b)},
$S(){return this.d.h("@<0>").l(this.b).l(this.c).h("1(+(2,3))")}}
A.e3.prototype={
A(a){var s,r,q,p=this,o=p.a.A(a)
if(o instanceof A.u)return o
s=p.b.A(o)
if(s instanceof A.u)return s
r=p.c.A(s)
if(r instanceof A.u)return r
q=p.$ti
s=q.h("+(1,2,3)").a(new A.d3(o.gF(),s.gF(),r.gF()))
return new A.B(s,r.a,r.b,q.h("B<+(1,2,3)>"))},
t(a,b){b=this.a.t(a,b)
if(b<0)return-1
b=this.b.t(a,b)
if(b<0)return-1
b=this.c.t(a,b)
if(b<0)return-1
return b},
gab(){return A.h([this.a,this.b,this.c],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=s.$ti.h("l<1>").a(b)
if(s.b.n(0,a))s.b=s.$ti.h("l<2>").a(b)
if(s.c.n(0,a))s.c=s.$ti.h("l<3>").a(b)}}
A.hQ.prototype={
$1(a){var s=this
s.b.h("@<0>").l(s.c).l(s.d).h("+(1,2,3)").a(a)
return s.a.$3(a.a,a.b,a.c)},
$S(){var s=this
return s.e.h("@<0>").l(s.b).l(s.c).l(s.d).h("1(+(2,3,4))")}}
A.e4.prototype={
A(a){var s,r,q,p,o=this,n=o.a.A(a)
if(n instanceof A.u)return n
s=o.b.A(n)
if(s instanceof A.u)return s
r=o.c.A(s)
if(r instanceof A.u)return r
q=o.d.A(r)
if(q instanceof A.u)return q
p=o.$ti
r=p.h("+(1,2,3,4)").a(new A.eF([n.gF(),s.gF(),r.gF(),q.gF()]))
return new A.B(r,q.a,q.b,p.h("B<+(1,2,3,4)>"))},
t(a,b){var s=this
b=s.a.t(a,b)
if(b<0)return-1
b=s.b.t(a,b)
if(b<0)return-1
b=s.c.t(a,b)
if(b<0)return-1
b=s.d.t(a,b)
if(b<0)return-1
return b},
gab(){var s=this
return A.h([s.a,s.b,s.c,s.d],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=s.$ti.h("l<1>").a(b)
if(s.b.n(0,a))s.b=s.$ti.h("l<2>").a(b)
if(s.c.n(0,a))s.c=s.$ti.h("l<3>").a(b)
if(s.d.n(0,a))s.d=s.$ti.h("l<4>").a(b)}}
A.hS.prototype={
$1(a){var s=this,r=s.b.h("@<0>").l(s.c).l(s.d).l(s.e).h("+(1,2,3,4)").a(a).a
return s.a.$4(r[0],r[1],r[2],r[3])},
$S(){var s=this
return s.f.h("@<0>").l(s.b).l(s.c).l(s.d).l(s.e).h("1(+(2,3,4,5))")}}
A.e5.prototype={
A(a){var s,r,q,p,o,n=this,m=n.a.A(a)
if(m instanceof A.u)return m
s=n.b.A(m)
if(s instanceof A.u)return s
r=n.c.A(s)
if(r instanceof A.u)return r
q=n.d.A(r)
if(q instanceof A.u)return q
p=n.e.A(q)
if(p instanceof A.u)return p
o=n.$ti
q=o.h("+(1,2,3,4,5)").a(new A.eI([m.gF(),s.gF(),r.gF(),q.gF(),p.gF()]))
return new A.B(q,p.a,p.b,o.h("B<+(1,2,3,4,5)>"))},
t(a,b){var s=this
b=s.a.t(a,b)
if(b<0)return-1
b=s.b.t(a,b)
if(b<0)return-1
b=s.c.t(a,b)
if(b<0)return-1
b=s.d.t(a,b)
if(b<0)return-1
b=s.e.t(a,b)
if(b<0)return-1
return b},
gab(){var s=this
return A.h([s.a,s.b,s.c,s.d,s.e],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=s.$ti.h("l<1>").a(b)
if(s.b.n(0,a))s.b=s.$ti.h("l<2>").a(b)
if(s.c.n(0,a))s.c=s.$ti.h("l<3>").a(b)
if(s.d.n(0,a))s.d=s.$ti.h("l<4>").a(b)
if(s.e.n(0,a))s.e=s.$ti.h("l<5>").a(b)}}
A.hT.prototype={
$1(a){var s=this,r=s.b.h("@<0>").l(s.c).l(s.d).l(s.e).l(s.f).h("+(1,2,3,4,5)").a(a).a
return s.a.$5(r[0],r[1],r[2],r[3],r[4])},
$S(){var s=this
return s.r.h("@<0>").l(s.b).l(s.c).l(s.d).l(s.e).l(s.f).h("1(+(2,3,4,5,6))")}}
A.e6.prototype={
A(a){var s,r,q,p,o,n,m,l,k=this,j=k.a.A(a)
if(j instanceof A.u)return j
s=k.b.A(j)
if(s instanceof A.u)return s
r=k.c.A(s)
if(r instanceof A.u)return r
q=k.d.A(r)
if(q instanceof A.u)return q
p=k.e.A(q)
if(p instanceof A.u)return p
o=k.f.A(p)
if(o instanceof A.u)return o
n=k.r.A(o)
if(n instanceof A.u)return n
m=k.w.A(n)
if(m instanceof A.u)return m
l=k.$ti
n=l.h("+(1,2,3,4,5,6,7,8)").a(new A.eJ([j.gF(),s.gF(),r.gF(),q.gF(),p.gF(),o.gF(),n.gF(),m.gF()]))
return new A.B(n,m.a,m.b,l.h("B<+(1,2,3,4,5,6,7,8)>"))},
t(a,b){var s=this
b=s.a.t(a,b)
if(b<0)return-1
b=s.b.t(a,b)
if(b<0)return-1
b=s.c.t(a,b)
if(b<0)return-1
b=s.d.t(a,b)
if(b<0)return-1
b=s.e.t(a,b)
if(b<0)return-1
b=s.f.t(a,b)
if(b<0)return-1
b=s.r.t(a,b)
if(b<0)return-1
b=s.w.t(a,b)
if(b<0)return-1
return b},
gab(){var s=this
return A.h([s.a,s.b,s.c,s.d,s.e,s.f,s.r,s.w],t.C)},
a5(a,b){var s=this
s.aw(a,b)
if(s.a.n(0,a))s.a=s.$ti.h("l<1>").a(b)
if(s.b.n(0,a))s.b=s.$ti.h("l<2>").a(b)
if(s.c.n(0,a))s.c=s.$ti.h("l<3>").a(b)
if(s.d.n(0,a))s.d=s.$ti.h("l<4>").a(b)
if(s.e.n(0,a))s.e=s.$ti.h("l<5>").a(b)
if(s.f.n(0,a))s.f=s.$ti.h("l<6>").a(b)
if(s.r.n(0,a))s.r=s.$ti.h("l<7>").a(b)
if(s.w.n(0,a))s.w=s.$ti.h("l<8>").a(b)}}
A.hU.prototype={
$1(a){var s=this,r=s.b.h("@<0>").l(s.c).l(s.d).l(s.e).l(s.f).l(s.r).l(s.w).l(s.x).h("+(1,2,3,4,5,6,7,8)").a(a).a
return s.a.$8(r[0],r[1],r[2],r[3],r[4],r[5],r[6],r[7])},
$S(){var s=this
return s.y.h("@<0>").l(s.b).l(s.c).l(s.d).l(s.e).l(s.f).l(s.r).l(s.w).l(s.x).h("1(+(2,3,4,5,6,7,8,9))")}}
A.c9.prototype={
a5(a,b){var s,r,q,p
this.aw(a,b)
for(s=this.a,r=s.length,q=this.$ti.h("l<c9.R>"),p=0;p<r;++p)if(s[p].n(0,a))B.a.C(s,p,q.a(b))},
gab(){return this.a}}
A.b2.prototype={
A(a){var s,r,q=this.a.A(a)
if(!(q instanceof A.u))return q
s=this.$ti
r=s.c.a(this.b)
return new A.B(r,a.a,a.b,s.h("B<1>"))},
t(a,b){var s=this.a.t(a,b)
return s<0?b:s}}
A.ea.prototype={
A(a){var s,r,q,p,o=this,n=o.b.A(a)
if(n instanceof A.u)return n
s=o.a.A(n)
if(s instanceof A.u)return s
r=o.c.A(s)
if(r instanceof A.u)return r
q=o.$ti
p=q.c.a(s.gF())
return new A.B(p,r.a,r.b,q.h("B<1>"))},
t(a,b){b=this.b.t(a,b)
if(b<0)return-1
b=this.a.t(a,b)
if(b<0)return-1
return this.c.t(a,b)},
gab(){return A.h([this.b,this.a,this.c],t.C)},
a5(a,b){var s=this
s.c9(a,b)
if(s.b.n(0,a))s.b=b
if(s.c.n(0,a))s.c=b}}
A.f4.prototype={
A(a){var s=a.b,r=a.a
if(s<r.length)s=new A.u(this.a,r,s)
else s=new A.B(null,r,s,t.k2)
return s},
t(a,b){return b<a.length?-1:b},
k(a){return this.aK(0)+"["+this.a+"]"}}
A.bQ.prototype={
A(a){var s=this.$ti,r=s.c.a(this.a)
return new A.B(r,a.a,a.b,s.h("B<1>"))},
t(a,b){return b},
k(a){return this.aK(0)+"["+A.i(this.a)+"]"}}
A.eW.prototype={
k(a){return this.aK(0)+"["+this.b+"]"}}
A.cV.prototype={
A(a){var s,r=a.a,q=a.b
if(q<r.length&&this.a.a1(r.charCodeAt(q))){s=r[q]
return new A.B(s,r,q+1,t.y)}return new A.u(this.b,r,q)},
t(a,b){return b<a.length&&this.a.a1(a.charCodeAt(b))?b+1:-1}}
A.eQ.prototype={
A(a){var s,r=a.a,q=a.b
if(q<r.length){s=r[q]
return new A.B(s,r,q+1,t.y)}return new A.u(this.b,r,q)},
t(a,b){return b<a.length?b+1:-1}}
A.fE.prototype={
A(a){var s=a.a,r=a.b,q=this.a
if(B.c.av(s,q,r))return new A.B(q,s,r+q.length,t.y)
return new A.u(this.b,s,r)},
t(a,b){var s=this.a
return B.c.av(a,s,b)?b+s.length:-1}}
A.em.prototype={
A(a){var s,r,q,p=a.a,o=a.b,n=p.length
if(o<n){s=p.charCodeAt(o)
r=o+1
if((s&64512)===55296&&r<n){q=p.charCodeAt(r)
if((q&64512)===56320){s=65536+((s&1023)<<10)+(q&1023);++r}}if(this.a.a1(s)){n=B.c.G(p,o,r)
return new A.B(n,p,r,t.y)}}return new A.u(this.b,p,o)},
t(a,b){var s,r,q,p=a.length
if(b<p){s=b+1
r=a.charCodeAt(b)
if((r&64512)===55296&&s<p){q=a.charCodeAt(s)
if((q&64512)===56320){r=65536+((r&1023)<<10)+(q&1023)
b=s+1}else b=s}else b=s
if(this.a.a1(r))return b}return-1}}
A.eR.prototype={
A(a){var s,r=a.a,q=a.b,p=r.length
if(q<p){s=q+1
if((r.charCodeAt(q)&64512)===55296&&s<p&&(r.charCodeAt(s)&64512)===56320)++s
p=B.c.G(r,q,s)
return new A.B(p,r,s,t.y)}return new A.u(this.b,r,q)},
t(a,b){var s,r=a.length
if(b<r){s=b+1
return(a.charCodeAt(b)&64512)===55296&&s<r&&(a.charCodeAt(s)&64512)===56320?s+1:s}return-1}}
A.fv.prototype={
A(a){var s=this,r=a.a,q=a.b,p=r.length,o=s.d,n=s.a,m=q,l=0
for(;;){if(!(l<o&&m<p&&n.a1(r.charCodeAt(m))))break;++m;++l}if(l>=s.c){o=B.c.G(r,q,m)
o=new A.B(o,r,m,t.y)}else o=new A.u(s.b,r,m)
return o},
t(a,b){var s=a.length,r=this.d,q=this.a,p=0
for(;;){if(!(p<r&&b<s&&q.a1(a.charCodeAt(b))))break;++b;++p}return p>=this.c?b:-1},
k(a){var s=this,r=s.aK(0),q=s.d
return r+"["+s.b+", "+s.c+".."+A.i(q===9007199254740991?"*":q)+"]"}}
A.aw.prototype={
A(a){var s,r,q,p,o,n,m,l,k,j=this
for(s=j.b,r=j.$ti,q=r.h("w<1>"),p=a,o=null,n=0;n<s;p=m){m=j.a.A(p)
if(m instanceof A.u)return m
if(o==null){o=A.h([],q)
l=o}else l=o
B.a.i(l,m.gF());++n}if(o==null)o=A.h([],q)
for(s=j.c;;p=m){k=j.e.A(p)
if(k instanceof A.u){if(o.length>=s)return k
m=j.a.A(p)
if(m instanceof A.u)return k
B.a.i(o,m.gF())}else{r.h("m<1>").a(o)
return new A.B(o,p.a,p.b,r.h("B<m<1>>"))}}},
t(a,b){var s,r,q,p,o=this
for(s=o.b,r=b,q=0;q<s;r=p){p=o.a.t(a,r)
if(p<0)return-1;++q}for(s=o.c;;r=p)if(o.e.t(a,r)<0){if(q>=s)return-1
p=o.a.t(a,r)
if(p<0)return-1;++q}else return r}}
A.dz.prototype={
gab(){return A.h([this.a,this.e],t.C)},
a5(a,b){this.c9(a,b)
if(this.e.n(0,a))this.e=b}}
A.dV.prototype={
A(a){var s,r,q,p,o,n,m,l,k=this
for(s=k.b,r=k.$ti,q=r.h("w<1>"),p=a,o=null,n=0;n<s;p=m){m=k.a.A(p)
if(m instanceof A.u)return m
if(o==null){o=A.h([],q)
l=o}else l=o
B.a.i(l,m.gF());++n}if(o==null)o=A.h([],q)
for(s=k.c;o.length<s;p=m){m=k.a.A(p)
if(m instanceof A.u)break
B.a.i(o,m.gF())}r.h("m<1>").a(o)
return new A.B(o,p.a,p.b,r.h("B<m<1>>"))},
t(a,b){var s,r,q,p,o=this
for(s=o.b,r=b,q=0;q<s;r=p){p=o.a.t(a,r)
if(p<0)return-1;++q}for(s=o.c;q<s;r=p){p=o.a.t(a,r)
if(p<0)break;++q}return r}}
A.cf.prototype={
k(a){var s=this.aK(0),r=this.c
return s+"["+this.b+".."+A.i(r===9007199254740991?"*":r)+"]"}}
A.dR.prototype={
gB(){var s=this.w
s===$&&A.a2()
return s},
p(){var s,r,q,p,o,n,m,l,k=this
if(k.r)return!1
for(s=k.b,r=s.length,q=t.L,p=k.d,o=k.a;n=k.f,n<r;){m=o.A(new A.bf(s,n))
if(m instanceof A.B){l=m.b
r=k.$ti.c.a(m.e)
k.w=r
k.f=l>n?l:n+1
k.c.$4$buffer$start$stop(r,s,n,l)
return!0}++k.f
p.$1(q.a(m))}k.r=!0
k.e.$2$buffer$position(s,n)
return!1},
$iE:1}
A.i6.prototype={
dM(a,b,c,d){a.S(B.o)
a.ae()
B.a.i(a.a,30)
a.af(b)
a.af(c)
a.af(d==null?65535:d)}}
A.bn.prototype={
O(){return"_CurrentSection."+this.b}}
A.i5.prototype={
ae(){if(this.Q)return
B.a.i(this.a,48)
this.Q=!0},
S(a){var s,r=this.as
if(r.a>a.a){s=a.b
if(0>=s.length)return A.b(s,0)
throw A.f(A.K(B.c.hh(s[0])+B.c.X(s,1)+" must be encoded together (current phase is "+r.b+")."))}this.as=a},
eM(a){var s,r=this.a
if(a!=null){s=a.length
B.a.i(r,s)
this.bq(8)
B.a.m(this.a,J.bd(B.F.gJ(a),a.byteOffset,8*s))}else B.a.i(r,0)},
af(a){var s,r=this.c
r.$flags&2&&A.V(r,10)
r.setUint16(0,a,!0)
r=this.a
s=this.d
s===$&&A.a2()
B.a.m(r,A.bk(s,0,A.d9(2,"count",t.S),A.o(s).h("c.E")))},
eu(a){var s,r=this.c
r.$flags&2&&A.V(r,11)
r.setUint32(0,a,!0)
r=this.a
s=this.d
s===$&&A.a2()
B.a.m(r,A.bk(s,0,A.d9(4,"count",t.S),A.o(s).h("c.E")))},
cD(a){this.bq(4)
B.a.m(this.a,J.bd(B.dM.gJ(a),a.byteOffset,4*a.length))},
a7(a){var s,r=this.c
r.$flags&2&&A.V(r,12)
r.setFloat32(0,a,!0)
r=this.a
s=this.d
s===$&&A.a2()
B.a.m(r,A.bk(s,0,A.d9(4,"count",t.S),A.o(s).h("c.E")))},
cC(a){this.bq(4)
B.a.m(this.a,J.bd(B.ap.gJ(a),a.byteOffset,4*a.length))},
bq(a){var s,r=this.a,q=B.e.al(r.length,a)
if(q!==0){s=$.cz()
B.a.m(r,A.bk(s,0,A.d9(a-q,"count",t.S),A.o(s).h("c.E")))}}}
A.hz.prototype={
a6(a,b,c){c.a(a)
c.h("aN<0,e>").a(b)
return b.bk(a,new A.hA(b))},
bG(a){var s=null
B.a.i(this.r,new A.av(s,B.d5,s,this.a6(a,this.a,t.Z),s,s))},
eR(a,b,c,d){var s,r,q,p=this
if(a.a.length===0)return
s=p.a6(a,p.b,t.V)
r=p.a6(b,p.a,t.Z)
q=d!=null?p.w.j(0,d):null
B.a.i(p.r,new A.av(c,B.ah,s,r,q,null))}}
A.hA.prototype={
$0(){return this.a.a},
$S:24}
A.y.prototype={
gu(a){return A.G(this.a,this.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.y&&b.a===this.a&&b.b===this.b},
k(a){return"Point("+A.i(this.a)+", "+A.i(this.b)+")"}}
A.ay.prototype={
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.ay&&b.a===s.a&&b.b===s.b&&b.c===s.c&&b.d===s.d},
k(a){var s=this
return"Rect.fromLTRB("+A.i(s.a)+", "+A.i(s.b)+", "+A.i(s.c)+", "+A.i(s.d)+")"}}
A.f5.prototype={}
A.f3.prototype={}
A.au.prototype={
gbn(){var s=this.a,r=this.c
return Math.sqrt(s*s+r*r)},
gbo(){var s=this.b,r=this.d
return Math.sqrt(s*s+r*r)},
dR(a){var s,r=this
if(r.a===1&&r.d===1&&r.b===0&&r.c===0)return a
s=(r.gbn()+r.gbo())/2
if(Math.abs(s-1)<1e-10)return a
return s*(a==null?1:a)},
hd(a){var s,r,q,p,o,n,m,l=this
if(a===0)return l
s=Math.cos(a)
r=Math.sin(a)
q=l.a
p=l.c
o=l.b
n=l.d
m=-r
return A.br(q*s+p*r,o*s+n*r,q*m+p*s,o*m+n*s,l.e,l.f,l.r)},
gd5(){var s=this,r=s.a
return r>0&&s.b===0&&s.c===0&&s.d>0&&s.r===r},
c4(a,b){var s=this
if(a===1&&b===1)return s
return A.br(s.a*a,s.b*a,s.c*b,s.d*b,s.e,s.f,s.r*a)},
ak(a,b){var s=this,r=s.a,q=s.b,p=s.c,o=s.d
return A.br(r,q,p,o,r*a+p*b+s.e,q*a+o*b+s.f,s.r)},
a_(a){var s=this,r=s.a,q=a.a,p=s.c,o=a.b,n=s.b,m=s.d,l=a.c,k=a.d,j=a.e,i=a.f
return A.br(r*q+p*o,n*q+m*o,r*l+p*k,n*l+m*k,r*j+p*i+s.e,n*j+m*i+s.f,s.r*a.r)},
ai(a){var s=this,r=a.a,q=a.b
return new A.y(s.a*r+s.c*q+s.e,s.b*r+s.d*q+s.f)},
aD(){var s=this
return new Float64Array(A.bL(A.h([s.a,s.b,0,0,s.c,s.d,0,0,0,0,s.r,0,s.e,s.f,0,1],t.n)))},
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,s.f,s.r,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.au&&b.a===s.a&&b.b===s.b&&b.c===s.c&&b.d===s.d&&b.e===s.e&&b.f===s.f&&b.r===s.r},
k(a){var s=this
return"[ "+A.i(s.a)+", "+A.i(s.c)+", "+A.i(s.e)+" ]\n[ "+A.i(s.b)+", "+A.i(s.d)+", "+A.i(s.f)+" ]\n[ 0.0, 0.0, 1.0 ] // _m4_10 = "+A.i(s.r)+"\n"}}
A.fq.prototype={
O(){return"PathFillType."+this.b}}
A.cP.prototype={
O(){return"PathCommandType."+this.b}}
A.bA.prototype={}
A.ab.prototype={
aj(a){var s=a.ai(new A.y(this.b,this.c))
return new A.ab(s.a,s.b,B.j)},
gu(a){return A.G(this.a,this.b,this.c,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.ab&&b.b===this.b&&b.c===this.c},
k(a){return"LineToCommand("+A.i(this.b)+", "+A.i(this.c)+")"}}
A.ax.prototype={
aj(a){var s=a.ai(new A.y(this.b,this.c))
return new A.ax(s.a,s.b,B.q)},
gu(a){return A.G(this.a,this.b,this.c,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.ax&&b.b===this.b&&b.c===this.c},
k(a){return"MoveToCommand("+A.i(this.b)+", "+A.i(this.c)+")"}}
A.a6.prototype={
d1(a){var s=this
return new A.hx().$5(a,new A.y(s.b,s.c),new A.y(s.d,s.e),new A.y(s.f,s.r),0)},
aj(a){var s=this,r=a.ai(new A.y(s.b,s.c)),q=a.ai(new A.y(s.d,s.e)),p=a.ai(new A.y(s.f,s.r))
return new A.a6(r.a,r.b,q.a,q.b,p.a,p.b,B.i)},
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,s.f,s.r,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.a6&&b.b===s.b&&b.c===s.c&&b.d===s.d&&b.e===s.e&&b.f===s.f&&b.r===s.r},
k(a){var s=this
return"CubicToCommand("+A.i(s.b)+", "+A.i(s.c)+", "+A.i(s.d)+", "+A.i(s.e)+", "+A.i(s.f)+", "+A.i(s.r)+")"}}
A.hx.prototype={
$5(a,b,c,d,e){var s
if(A.dU(b,A.cd(a,d,0.3333333333333333))>1.5||A.dU(c,A.cd(a,d,0.6666666666666666))>1.5){s=A.ki(a,b,c,d,0.5)
e=this.$5(s[0],s[1],s[2],s[3],e)
e=this.$5(s[3],s[4],s[5],s[6],e)}else e+=A.dU(a,d)
return e},
$S:25}
A.cB.prototype={
aj(a){return this},
gu(a){return A.cR(this.a)},
n(a,b){if(b==null)return!1
return b instanceof A.cB},
k(a){return"CloseCommand()"}}
A.am.prototype={
cR(a){var s,r,q,p,o,n,m,l=a.a,k=(a.c-l)*0.5,j=a.b,i=(a.d-j)*0.5
l+=k
j+=i
s=0.551915024494*k
r=0.551915024494*i
q=j-i
p=this.a
B.a.i(p,new A.ax(l,q,B.q))
o=l+s
n=l+k
m=j-r
B.a.i(p,new A.a6(o,q,n,m,n,j,B.i))
r=j+r
i=j+i
B.a.i(p,new A.a6(n,r,o,i,l,i,B.i))
s=l-s
k=l-k
B.a.i(p,new A.a6(s,i,k,r,k,j,B.i))
B.a.i(p,new A.a6(k,m,s,q,l,q,B.i))
B.a.i(p,B.D)
return this},
cS(a){var s,r=a.a,q=a.b,p=this.a
B.a.i(p,new A.ax(r,q,B.q))
s=a.c
B.a.i(p,new A.ab(s,q,B.j))
q=a.d
B.a.i(p,new A.ab(s,q,B.j))
B.a.i(p,new A.ab(r,q,B.j))
B.a.i(p,B.D)
return this},
eS(a,b,c){var s,r,q,p,o,n,m,l,k,j,i,h,g
if(b===0&&c===0)return this.cS(a)
s=b*0.551915024494
r=c*0.551915024494
q=a.a
p=q+b
o=a.b
n=this.a
B.a.i(n,new A.ax(p,o,B.q))
m=q+(a.c-q)
l=m-b
B.a.i(n,new A.ab(l,o,B.j))
k=l+s
j=o+c
i=j-r
B.a.i(n,new A.a6(k,o,m,i,m,j,B.i))
h=o+(a.d-o)
g=h-c
B.a.i(n,new A.ab(m,g,B.j))
r=g+r
B.a.i(n,new A.a6(m,r,k,h,l,h,B.i))
B.a.i(n,new A.ab(p,h,B.j))
s=p-s
B.a.i(n,new A.a6(s,h,q,r,q,g,B.i))
B.a.i(n,new A.ab(q,j,B.j))
B.a.i(n,new A.a6(q,i,s,o,p,o,B.i))
B.a.i(n,B.D)
return this},
dm(a){var s,r=this.a,q=this.b
q===$&&A.a2()
s=A.fp(r,q)
if(a)B.a.fc(r)
return s},
aE(){return this.dm(!0)},
$in5:1}
A.ac.prototype={
dL(a){if(a===this.b)return this
return A.fp(this.a,a)},
aj(a){var s,r,q,p=A.h([],t.v)
for(s=this.a,r=s.length,q=0;q<s.length;s.length===r||(0,A.z)(s),++q)B.a.i(p,s[q].aj(a))
return A.fp(p,this.b)},
gu(a){return A.G(A.ah(this.a),this.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.ac&&A.aA(this.a,b.a,t.m9)&&b.b===this.b},
fh(a){t.H.a(a)
if(a.length===0)return this
return new A.iC(new A.iw(a),B.G,B.G,A.h([],t.v)).fg(this)},
bL(){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c=17976931348623157e292,b=-17976931348623157e292,a=this.a,a0=a.length
if(a0===0)return B.e7
for(s=t.n,r=t.a,q=t.D,p=t.j,o=b,n=o,m=c,l=m,k=0;k<a.length;a.length===a0||(0,A.z)(a),++k){j=a[k]
switch(j.a.a){case 0:p.a(j)
i=j.b
l=Math.min(i,l)
h=j.c
m=Math.min(h,m)
n=Math.max(i,n)
o=Math.max(h,o)
break
case 1:q.a(j)
i=j.b
l=Math.min(i,l)
h=j.c
m=Math.min(h,m)
n=Math.max(i,n)
o=Math.max(h,o)
break
case 2:r.a(j)
for(i=[A.h([j.b,j.c],s),A.h([j.d,j.e],s),A.h([j.f,j.r],s)],h=i.length,g=0;g<h;++g){f=i[g]
e=f.length
if(0>=e)return A.b(f,0)
d=f[0]
l=Math.min(d,l)
if(1>=e)return A.b(f,1)
e=f[1]
m=Math.min(e,m)
n=Math.max(d,n)
o=Math.max(e,o)}break
case 3:break}}return new A.ay(l,m,n,o)},
k(a){var s,r=this.a
r=r.length!==0?"Path("+("\n  commands: <PathCommand>"+A.i(r)+","):"Path("
s=this.b
r=(s!==B.m?r+("\n  fillType: "+s.k(0)+","):r)+"\n)"
return r.charCodeAt(0)==0?r:r}}
A.iw.prototype={
gbX(){var s=this,r=s.b,q=s.a,p=q.length
if(r>=p)r=s.b=0
s.b=r+1
if(!(r<p))return A.b(q,r)
return q[r]}}
A.iC.prototype={
gq(a){var s=this.b
s===$&&A.a2()
return s},
ck(a){var s,r,q,p,o,n,m,l,k=this,j=A.dU(k.c,a)
if(!(j<=0)){s=k.b
s===$&&A.a2()
s=s<=0}else s=!0
if(s)return
s=k.f
r=a.a
q=a.b
p=k.a
for(;;){o=k.b
o===$&&A.a2()
if(!(j>=o))break
n=o/j
o=k.c
m=1-n
k.c=new A.y(m*o.a+n*r,m*o.b+n*q)
k.b=p.gbX()
o=k.e
o===$&&A.a2()
m=k.c
l=m.a
m=m.b
if(o)B.a.i(s,new A.ab(l,m,B.j))
else B.a.i(s,new A.ax(l,m,B.q))
j=A.dU(k.c,a)
k.e=!k.e}if(j>0){k.b=o-j
p=k.e
p===$&&A.a2()
if(p)B.a.i(s,new A.ab(r,q,B.j))}k.c=a},
e7(a){var s,r,q,p,o,n=this,m=null,l=a.d1(n.c),k=n.a,j=n.f
for(;;){s=n.b
s===$&&A.a2()
if(!(l>=s))break
r=A.ki(n.c,new A.y(a.b,a.c),new A.y(a.d,a.e),new A.y(a.f,a.r),s/l)
s=n.c=r[3]
q=n.e
q===$&&A.a2()
if(q){s=A.U(r)
q=new A.j(r,1,m,s.h("j<1>"))
q.v(r,1,m,s.c)
p=q.dk(0,3).dl(0)
q=p.length
if(0>=q)return A.b(p,0)
s=p[0]
if(1>=q)return A.b(p,1)
o=p[1]
if(2>=q)return A.b(p,2)
q=p[2]
B.a.i(j,new A.a6(s.a,s.b,o.a,o.b,q.a,q.b,B.i))}else B.a.i(j,new A.ax(s.a,s.b,B.q))
s=A.U(r)
q=new A.j(r,4,m,s.h("j<1>"))
q.v(r,4,m,s.c)
p=q.dk(0,3).dl(0)
q=p.length
if(0>=q)return A.b(p,0)
s=p[0]
if(1>=q)return A.b(p,1)
o=p[1]
if(2>=q)return A.b(p,2)
q=p[2]
a=new A.a6(s.a,s.b,o.a,o.b,q.a,q.b,B.i)
n.b=k.gbX()
l=a.d1(n.c)
n.e=!n.e}n.b=s-l
n.c=new A.y(a.f,a.r)
k=n.e
k===$&&A.a2()
if(k)B.a.i(j,a)},
fg(a){var s,r,q,p,o,n,m,l,k=this
k.b=k.a.gbX()
k.e=!0
for(s=a.a,r=s.length,q=t.a,p=t.D,o=t.j,n=k.f,m=0;m<s.length;s.length===r||(0,A.z)(s),++m){l=s[m]
switch(l.a.a){case 0:o.a(l)
k.d=k.c=new A.y(l.b,l.c)
B.a.i(n,l)
break
case 1:p.a(l)
k.ck(new A.y(l.b,l.c))
break
case 2:k.e7(q.a(l))
break
case 3:k.ck(k.d)
k.c=k.d
break}}return A.fp(n,a.b)}}
A.dS.prototype={
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.dS&&b.a===s.a&&b.b===s.b&&b.c===s.c&&b.d===s.d&&b.e.n(0,s.e)}}
A.bU.prototype={
O(){return"ImageFormat."+this.b}}
A.hE.prototype={}
A.hO.prototype={}
A.hD.prototype={}
A.hH.prototype={}
A.i7.prototype={}
A.hv.prototype={}
A.d.prototype={
k(a){return"Color(0x"+B.c.dd(B.e.c1(this.a,16),8,"0")+")"},
gu(a){return this.a},
n(a,b){if(b==null)return!1
return b instanceof A.d&&b.a===this.a}}
A.aZ.prototype={}
A.bg.prototype={
bI(a,b){var s,r,q,p=this,o=p.f
if(o==null)o=B.h
s=p.e
switch((s==null?B.P:s).a){case 0:s=a.a
r=a.b
o=b.ak(s,r).c4(a.c-s,a.d-r).a_(o)
break
case 1:o=b.a_(o)
break
case 2:break}s=o.ai(p.r)
r=o.ai(p.w)
q=p.d
if(q==null)q=B.a1
return new A.bg(s,r,p.a,p.b,p.c,q,B.aj,null)},
bK(a){var s,r,q,p,o=this,n=o.b
if(n==null)n=a.b
s=o.c
if(s==null)s=a.c
r=o.d
if(r==null)r=a.d
q=o.e
if(q==null)q=a.e
p=o.f
if(p==null)p=a.f
return new A.bg(o.r,o.w,o.a,n,s,r,q,p)},
gu(a){var s,r=this,q=r.b
q=A.ah(q==null?A.h([],t.W):q)
s=r.c
return A.G(r.a,r.r,r.w,q,A.ah(s==null?A.h([],t.n):s),r.d,r.e,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.bg&&b.a===s.a&&b.r.n(0,s.r)&&b.w.n(0,s.w)&&A.aA(b.b,s.b,t.G)&&A.aA(b.c,s.c,t.i)&&b.d==s.d&&b.e==s.e},
k(a){var s=this,r=s.r.k(0),q=s.w.k(0),p=A.i(s.b),o=A.i(s.c),n=A.i(s.d),m=s.f
m=m==null?"":"Float64List.fromList("+A.i(m.aD())+"), "
return"LinearGradient(id: '"+s.a+"', from: "+r+", to: "+q+", colors: <Color>"+p+", offsets: <double>"+o+", tileMode: "+n+", "+m+"unitMode: "+A.i(s.e)+")"}}
A.dt.prototype={
O(){return"GradientUnitMode."+this.b}}
A.bi.prototype={
bI(a,b){var s,r,q=this,p=q.f
if(p==null)p=B.h
s=q.e
switch((s==null?B.P:s).a){case 0:s=a.a
r=a.b
p=b.ak(s,r).c4(a.c-s,a.d-r).a_(p)
break
case 1:p=b.a_(p)
break
case 2:break}s=q.d
if(s==null)s=B.a1
return new A.bi(q.r,q.w,q.x,q.a,q.b,q.c,s,B.aj,p)},
bK(a){var s,r,q,p,o=this,n=o.b
if(n==null)n=a.b
s=o.c
if(s==null)s=a.c
r=o.f
if(r==null)r=a.f
q=o.e
if(q==null)q=a.e
p=o.d
if(p==null)p=a.d
return new A.bi(o.r,o.w,o.x,o.a,n,s,p,q,r)},
gu(a){var s,r=this,q=r.b
q=A.ah(q==null?A.h([],t.W):q)
s=r.c
return A.G(r.a,r.r,r.w,q,A.ah(s==null?A.h([],t.n):s),r.d,r.f,r.x,r.e,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.bi&&b.a===s.a&&b.r.n(0,s.r)&&b.w===s.w&&J.a4(b.x,s.x)&&A.aA(b.b,s.b,t.G)&&A.aA(b.c,s.c,t.i)&&J.a4(b.f,s.f)&&b.d==s.d&&b.e==s.e},
k(a){var s=this,r=s.r.k(0),q=A.i(s.b),p=A.i(s.c),o=A.i(s.d),n=s.f
n=n==null?"":"transform: Float64List.fromList(<double>"+A.i(n.aD())+") ,"
return"RadialGradient(id: '"+s.a+"', center: "+r+", radius: "+A.i(s.w)+", colors: <Color>"+q+", offsets: <double>"+p+", tileMode: "+o+", "+n+"focalPoint: "+A.i(s.x)+", unitMode: "+A.i(s.e)+")"}}
A.aF.prototype={
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.aF&&b.a===s.a&&J.a4(b.b,s.b)&&J.a4(b.c,s.c)&&b.d==s.d&&b.e==s.e},
k(a){var s=this,r="Paint(blendMode: "+s.a.k(0),q=s.b
if(q!=null)r+=", stroke: "+q.k(0)
q=s.c
if(q!=null)r+=", fill: "+q.k(0)
q=s.d
if(q!=null)r+=", filterBlurX: "+A.i(q)
q=s.e
r=(q!=null?r+(", filterBlurY: "+A.i(q)):r)+")"
return r.charCodeAt(0)==0?r:r}}
A.cW.prototype={
gu(a){var s=this
return A.G(B.dX,s.a,s.b,s.c,s.d,s.e,s.f,B.b,B.b,B.b,B.b)},
n(a,b){var s,r=this
if(b==null)return!1
if(b instanceof A.cW){s=b.a
s=r.a.a===s.a&&J.a4(b.b,r.b)&&b.c==r.c&&b.d==r.d&&b.e==r.e&&b.f==r.f}else s=!1
return s},
k(a){var s=this,r="Stroke(color: "+s.a.k(0),q=s.b
if(q!=null)r+=", shader: "+q.k(0)
q=s.c
if(q!=null)r+=", cap: "+q.k(0)
q=s.d
if(q!=null)r+=", join: "+q.k(0)
q=s.e
if(q!=null)r+=", miterLimit: "+A.i(q)
q=s.f
r=(q!=null?r+(", width: "+A.i(q)):r)+")"
return r.charCodeAt(0)==0?r:r}}
A.bR.prototype={
gu(a){return A.G(B.dW,this.a,this.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){var s
if(b==null)return!1
if(b instanceof A.bR){s=b.a
s=this.a.a===s.a&&J.a4(b.b,this.b)}else s=!1
return s},
k(a){var s="Fill(color: "+this.a.k(0),r=this.b
s=(r!=null?s+(", shader: "+r.k(0)):s)+")"
return s.charCodeAt(0)==0?s:s}}
A.a5.prototype={
O(){return"BlendMode."+this.b}}
A.fn.prototype={
O(){return"PaintingStyle."+this.b}}
A.ed.prototype={
O(){return"StrokeCap."+this.b}}
A.ee.prototype={
O(){return"StrokeJoin."+this.b}}
A.ek.prototype={
O(){return"TileMode."+this.b}}
A.ej.prototype={
gu(a){var s=this
return A.G(s.a,s.c,s.b,s.d,s.e,s.f,B.b,B.b,B.b,B.b,B.b)},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.ej&&b.a==s.a&&b.c==s.c&&b.b==s.b&&b.d==s.d&&b.e===s.e&&J.a4(b.f,s.f)},
k(a){var s=this,r="TextPosition(reset: "+s.e,q=s.a
if(q!=null)r+=", x: "+A.i(q)
q=s.c
if(q!=null)r+=", y: "+A.i(q)
q=s.b
if(q!=null)r+=", dx: "+A.i(q)
q=s.d
if(q!=null)r+=", dy: "+A.i(q)
q=s.f
r=(q!=null?r+(", transform: "+q.k(0)):r)+")"
return r.charCodeAt(0)==0?r:r}}
A.ei.prototype={
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,s.f,s.r,s.w,B.b,B.b,B.b)},
n(a,b){var s,r,q=this
if(b==null)return!1
s=!1
if(b instanceof A.ei)if(b.a===q.a)if(b.b===q.b)if(b.c===q.c)if(b.d==q.d)if(b.e===q.e){r=b.f
if(q.f.a===r.a)if(b.r===q.r)s=q.w.a===b.w.a}return s},
k(a){var s=this
return"TextConfig('"+s.a+"', "+A.i(s.b)+", '"+A.i(s.d)+"', "+s.e.k(0)+", "+A.i(s.c)+", "+s.f.k(0)+", "+s.r.k(0)+", "+s.w.k(0)+",)"}}
A.aX.prototype={
O(){return"FontWeight."+this.b}}
A.ck.prototype={
O(){return"TextDecorationStyle."+this.b}}
A.cj.prototype={
n(a,b){if(b==null)return!1
return b instanceof A.cj&&b.a===this.a},
gu(a){return B.e.gu(this.a)},
k(a){var s,r=this.a
if(r===0)return"TextDecoration.none"
s=A.h([],t.s)
if((r&1)!==0)B.a.i(s,"underline")
if((r&2)!==0)B.a.i(s,"overline")
if((r&4)!==0)B.a.i(s,"lineThrough")
r=s.length
if(r===1){if(0>=r)return A.b(s,0)
return"TextDecoration."+s[0]}return"TextDecoration.combine(["+B.a.aC(s,", ")+"])"}}
A.fg.prototype={
O(){return"MaskType."+this.b}}
A.C.prototype={
L(a,b){return this},
V(a){return this.L(a,!1)}}
A.h3.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dt(this,d.a(b))}}
A.fJ.prototype={
ac(a){var s=this.a
if(s.n(0,B.h))return a
return a.a_(s)}}
A.af.prototype={}
A.fR.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).bm(this,d.a(b))}}
A.bz.prototype={
aX(a,b,c,d,e,f,g){var s,r
t.lf.a(c)
s=t.ix
s.a(e)
s.a(g)
r=b!=null?new A.dk(c,b,a,a.b.r):a
if(d!=null){s=a.b
r=new A.dF(d,r,s.z,e,s.r)}if(f!=null)r=new A.dT(f,r,g,a.b.r)
B.a.i(this.d,r)},
bF(a,b,c,d){return this.aX(a,null,b,null,c,null,d)},
L(a,b){var s,r=this.b
if(b){s=a.go
if(s==null)s=r.go}else s=null
s=A.b3(r.cV(a,s),null,this.a)
B.a.m(s.d,this.d)
return s},
V(a){return this.L(a,!1)},
d3(a,b){var s,r,q,p=null,o=this.b,n=o.f,m=n==null,l=m?p:n.c
if(l==null)l=o.fy
o=o.z
s=o==null
r=!0
if(s)if(a==null){if(b==null)q=l!=null&&l!==1&&l!==0
else q=r
r=q}if(r){n=m?p:n.hf(B.e8,this.a)
if(n==null){n=A.dl(0,0,0,l==null?1:l)
n=new A.bR(n,p)}return new A.aF(s?B.w:o,p,n,a,b)}return p},
d2(){return this.d3(null,null)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dw(this,d.a(b))}}
A.fI.prototype={
bN(a,b,c){var s,r,q,p,o,n,m,l,k,j,i=null,h=this.ac(b),g=this.b,f=g.at
if(f==null)f=16
s=g.cy
r=s==null?i:s.aY(a.c-a.a,f)
s=g.dx
q=s==null?i:s.aY(a.d-a.b,f)
s=g.dy
p=s==null?i:s.aY(a.c-a.a,f)
g=g.fr
o=g==null?i:g.aY(a.d-a.b,f)
g=r==null
n=!g&&q!=null
s=p==null
m=!s&&o!=null
l=c!=null&&c.f==null&&g&&q==null&&s&&o==null
if(!h.n(0,B.h))if(h.gd5()){g=n||m
k=g}else k=!1
else k=!0
if(n){j=k?h.ai(new A.y(r,q)):new A.y(r,q)
r=j.a
q=j.b}if(m){j=k?h.ai(new A.y(p,o)):new A.y(p,o)
p=j.a
o=j.b}g=l||k?i:h
return new A.ej(r,p,q,o,this.r,g)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dK(this,d.a(b))},
L(a,b){var s,r=this.b
if(b){s=a.go
if(s==null)s=r.go}else s=null
s=A.kG(r.cV(a,s),this.r)
B.a.m(s.d,this.d)
return s},
V(a){return this.L(a,!1)}}
A.fC.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dI(this,d.a(b))}}
A.dk.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dr(this,d.a(b))},
L(a,b){var s=this
return new A.dk(s.b,s.c,s.d.L(a,b),s.a)},
V(a){return this.L(a,!1)}}
A.dF.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dv(this,d.a(b))},
L(a,b){var s=this
return new A.dF(s.b,s.c.L(a,b),s.d,s.e,s.a)},
V(a){return this.L(a,!1)}}
A.cQ.prototype={
b_(a,b){var s,r=null,q=this.b,p=q.e,o=p==null?r:p.dq(a,b)
p=q.f
s=p==null?r:p.c_(a,b,B.p)
if(s==null&&o==null)return r
q=q.z
return new A.aF(q==null?B.w:q,o,s,r,r)},
L(a,b){var s,r=this.b
if(b){s=a.go
if(s==null)s=r.go
s=a.bf(r,s,this.a)
r=s}else r=r.be(a)
return A.kv(this.d,r)},
V(a){return this.L(a,!1)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dz(this,d.a(b))}}
A.cF.prototype={
L(a,b){var s=this,r=s.b
r=b?a.bJ(r,s.a):r.be(a)
return A.kj(r,s.d,s.e)},
V(a){return this.L(a,!1)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).ds(this,d.a(b))}}
A.fH.prototype={
b_(a,b){var s,r=null,q=this.b,p=q.f,o=p==null?r:p.c_(a,b,B.p)
p=q.e
s=p==null?r:p.dq(a,b)
if(o==null&&s==null)return r
q=q.z
return new A.aF(q==null?B.w:q,s,o,r,r)},
L(a,b){var s=this.b,r=b?a.bJ(s,this.a):s.be(a)
return A.kF(this.d,r)},
V(a){return this.L(a,!1)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dJ(this,d.a(b))}}
A.f6.prototype={
L(a,b){var s=this,r=s.b
r=b?a.bJ(r,s.a):r.be(a)
return A.kl(s.d,s.e,r)},
V(a){return this.L(a,!1)},
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).du(this,d.a(b))}}
A.dT.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dA(this,d.a(b))},
L(a,b){var s=this
return new A.dT(s.b,s.c.L(a,b),s.d,s.a)},
V(a){return this.L(a,!1)}}
A.ix.prototype={
$1(a){return A.q(a).length!==0},
$S:5}
A.iy.prototype={
$1(a0){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b=this,a=null
if(a0==="SourceGraphic")return B.dv
if(a0==="SourceAlpha")return B.dB
s=b.a
if(s.I(0,a0))return a
r=b.b.j(0,a0)
if(r==null)return a
s.i(0,a0)
q=r.a
if(q==="merge"){p=A.h([],t.p)
for(q=r.c,o=q.length,n=0;n<q.length;q.length===o||(0,A.z)(q),++n){m=b.$1(q[n])
if(m==null){s.a4(0,a0)
return a}B.a.m(p,m)}s.a4(0,a0)
return p}m=b.$1(r.b)
s.a4(0,a0)
if(m==null)return a
l=A.h([],t.p)
for(s=m.length,o=r.f,k=r.r,q=q==="blur",j=r.d,j*=j,i=r.e,i*=i,n=0;n<m.length;m.length===s||(0,A.z)(m),++n){h=m[n]
g=h.a
f=h.b
e=h.c
d=h.d
c=h.e
if(q)B.a.i(l,new A.az(g,Math.sqrt(f*f+j),Math.sqrt(e*e+i),d,c))
else B.a.i(l,new A.az(g,f,e,d+o,c+k))}return l},
$S:26}
A.d4.prototype={}
A.b6.prototype={
bu(){var s,r,q=this,p=q.ax
for(s=q.c;s.p();){r=s.w
r===$&&A.a2()
if(r instanceof A.L&&!r.r)++q.ax
else if(r instanceof A.T)--q.ax
q.as=B.k
q.at=null
if(q.ax<p)return}},
aV(){return new A.aR(this.eC(),t.pe)},
eC(){var s=this
return function(){var r=0,q=2,p=[],o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,b0,b1,b2
return function $async$aV(b3,b4,b5){if(b4===1){p.push(b5)
r=q}for(;;)switch(r){case 0:b2=s.ax
o=s.c,n=t.e,m=s.a.a
case 3:if(!o.p()){r=4
break}l=o.w
l===$&&A.a2()
if(l instanceof A.L){k=n.a(s.e6(l.f))
if(!(k.j(0,"display")!=="none"&&k.j(0,"visibility")!=="hidden")){if(!l.r){++s.ax
s.bu()}r=3
break}s.at=l
j=s.ax===0?m:null
i=k.j(0,"id")
h=A.aa(k.j(0,"opacity"),!1)
g=h==null?null:B.f.a8(h,0,1)
f=s.b1(k.j(0,"color"),"color",i)
j=f==null?j:f
e=s.bc("x",k.j(0,"x"))
d=s.bc("y",k.j(0,"y"))
c=s.bc("dx",k.j(0,"dx"))
b=s.bc("dy",k.j(0,"dy"))
h=A.dp(e)
a=A.dp(d)
a0=A.dp(c)
a1=A.dp(b)
a2=k.j(0,"href")
a3=k.j(0,"color")
a3=(a3==null?null:a3.toLowerCase())==="none"?B.E:new A.bt(!1,j)
a4=s.er(k,g,j,i)
a5=s.ep(k,g,j,i)
a6=A.lA(k.j(0,"fill-rule"))
a7=A.lA(k.j(0,"clip-rule"))
a8=k.j(0,"clip-path")
a9=B.dI.j(0,k.j(0,"mix-blend-mode"))
b0=A.hr(k.j(0,"transform"))
if(b0==null)b0=B.h
s.as=new A.ef(k,i,a2,a3,a4,a5,b0,a6,a7,a8,a9,k.j(0,"font-family"),s.h3(k.j(0,"font-weight")),s.h2(k.j(0,"font-size")),s.h8(k.j(0,"text-decoration")),s.h9(k.j(0,"text-decoration-style")),s.b1(k.j(0,"text-decoration-color"),"text-decoration-color",i),null,null,h,s.h7(k.j(0,"text-anchor")),a,a0,a1,s.h4(k.j(0,"mask-type")),g,k.j(0,"filter"));++s.ax
b1=l.r}else b1=!1
r=5
return b3.b=l,1
case 5:if(b1||l instanceof A.T){--s.ax
s.as=B.k
s.at=null}if(s.ax<b2){r=1
break}r=3
break
case 4:case 1:return 0
case 2:return b3.c=p.at(-1),3}}}},
cd(a){var s,r,q=this,p=B.c.K(a),o=a.length,n=o!==0&&$.jt().h_(0,a)!=null,m=q.ay,l=(m==null?null:m.gda())==="tspan"
if(q.as.cy==null)if(!q.ch){m=l&&n
s=m}else s=!0
else s=!1
q.ch=p!==""&&B.c.av(a,$.jt(),o-1)
p=A.dd(a,"\n","")
p=B.c.K(A.dd(p,"\t"," "))
o=$.lS()
a=A.dd(p,o," ")
if(a.length===0){if(n&&l)q.ch=!0
return}p=q.r.gM(0)
o=s?" "+a:a
m=q.f
r=m.gar()
p.b.bF(A.kF(o,q.as),m.gaF(),r,r)},
es(){var s,r,q,p,o,n,m=this
for(s=m.aV(),r=s.$ti,s=new A.ar(s.a(),r.h("ar<1>")),q=m.r,r=r.c;s.p();){p=s.b
if(p==null)p=r.a(p)
if(p instanceof A.L){if(m.dW(p))continue
o=B.dE.j(0,p.e)
if(o==null){if(!p.r)m.bu()}else o.$2(m,!1)}else if(p instanceof A.T)m.fO(p)
else{if(!q.gbR(0))n=q.gM(0).a==="text"||q.gM(0).a==="tspan"
else n=!1
if(n)if(p instanceof A.aH)m.cd(p.e)
else if(p instanceof A.bH)m.cd(p.gF())}}if(m.Q==null)throw A.f(A.K("Invalid SVG data"))},
H(a,b){var s=this.as.a.j(0,a)
return s==null?b:s},
P(a){return this.H(a,null)},
bh(a){var s="url(#"+A.i(this.as.b)+")"
if(s!=="url(#)"){this.f.eP(s,a)
return!0}return!1},
aN(a,b){var s=this.r
s.b5(s.$ti.c.a(new A.d4(a.e,b)))
this.bh(b)},
eT(a){var s,r,q,p,o,n=this,m=B.al.j(0,a.e)
if(m==null)return!1
s=n.r.gM(0)
r=m.$1(n)
if(r==null)return!1
q=A.kv(r,n.as)
n.bh(q)
p=n.f
o=p.gar()
s.b.aX(q,n.as.y,p.gaF(),n.P("mask"),o,p.b2(n),o)
return!0},
dW(a){if(a.e==="defs"){if(!a.r)this.aN(a,A.b3(this.as,null,null))
return!0}return this.eT(a)},
fO(a){var s=this.r,r=a.e
for(;;){if(r===s.gM(0).a)s.gM(0)
if(!!1)break
s.di(0)}if(r===s.gM(0).a)s.di(0)
this.ay=a
if(r==="text")this.ch=!1},
h2(a){var s
if(a==null||a==="")return null
s=A.a0(a,null,this.a,!0)
if(s!=null)return s
a=B.c.K(a.toLowerCase())
s=$.ng.j(0,a)
if(s!=null)return s
throw A.f(A.K("Could not parse font-size: "+a))},
h8(a){if(a==null)return null
switch(a){case"none":return B.ax
case"underline":return B.eC
case"overline":return B.eD
case"line-through":return B.eE}throw A.f(A.ad('Attribute value for text-decoration="'+a+'" is not supported'))},
h9(a){if(a==null)return null
switch(a){case"solid":return B.aw
case"dashed":return B.eA
case"dotted":return B.ez
case"double":return B.ey
case"wavy":return B.eB}throw A.f(A.ad('Attribute value for text-decoration-style="'+a+'" is not supported'))},
h7(a){switch(a){case"end":return 1
case"middle":return 0.5
case"start":return 0
case"inherit":default:return null}},
h4(a){if(a==null)return null
switch(B.c.K(a).toLowerCase()){case"alpha":return B.an
case"luminance":return B.dL}return null},
cA(a){var s
if(a==="100%"||a==="")return 1/0
s=A.a0(a,null,this.a,!0)
return s==null?1/0:s},
cB(){var s,r,q,p,o,n,m,l=this,k=l.P("viewBox")
if(k==null)k=""
s=l.P("width")
if(s==null)s=""
r=l.P("height")
if(r==null)r=""
q=k===""
if(q&&s===""&&r==="")throw A.f(A.K("SVG did not specify dimensions\n\nThe SVG library looks for a `viewBox` or `width` and `height` attribute to determine the viewport boundary of the SVG.  Note that these attributes, as with all SVG attributes, are case sensitive.\nDuring processing, the following attributes were found:\n  "+l.as.a.k(0)))
if(q)return new A.hc(l.cA(s),l.cA(r),B.h)
p=B.c.aI(k,A.ao("[ ,]+",!0))
if(p.length<4)throw A.f(A.K("viewBox element must be 4 elements long"))
q=A.aa(p[2],!1)
q.toString
if(3>=p.length)return A.b(p,3)
o=A.aa(p[3],!1)
o.toString
if(0>=p.length)return A.b(p,0)
n=A.aa(p[0],!1)
n.toString
if(1>=p.length)return A.b(p,1)
m=A.aa(p[1],!1)
m.toString
return new A.hc(q,o,B.h.ak(-n,-m))},
dg(){switch(this.P("spreadMethod")){case"pad":return B.a1
case"repeat":return B.eF
case"reflect":return B.eG}return null},
de(){switch(this.P("gradientUnits")){case"userSpaceOnUse":return B.dl
case"objectBoundingBox":return B.P}return null},
em(a,b){switch(a){case"butt":return B.eb
case"round":return B.ec
case"square":return B.ed
default:return null}},
eq(a,b){switch(a){case"miter":return B.ee
case"bevel":return B.eg
case"round":return B.ef
default:return null}},
eo(a){var s,r,q,p,o,n,m
if(a==null||a==="")return null
else if(a==="none")return B.dx
s=B.c.aI(a,A.ao("[ ,]+",!0))
r=A.h([],t.n)
for(q=s.length,p=this.a,o=!1,n=0;n<s.length;s.length===q||(0,A.z)(s),++n){m=A.a0(s[n],null,p,!1)
m.toString
if(m!==0)o=!0
B.a.i(r,m)}if(r.length===0||!o)return null
return r},
eW(a,b){var s=A.hr(this.P("transform"))
if(s!=null)return a.aj(s)
else return a},
h3(a){if(a==null)return null
switch(a){case"normal":return B.O
case"bold":return B.ai
case"100":return B.de
case"200":return B.df
case"300":return B.dg
case"400":return B.O
case"500":return B.dh
case"600":return B.di
case"700":return B.ai
case"800":return B.dj
case"900":return B.dk}A.lI("Warning: "+('Invalid "font-weight": '+a)+". Ignoring invalid value.")
return null},
b1(a,b,c){var s=this.en(a,null)
return s},
en(a,b){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e="colorString"
if(a==null||a.length===0)return null
if(a==="none")return null
if(a.toLowerCase()==="currentcolor")return this.a.a
s=a.length
if(0>=s)return A.b(a,0)
if(a[0]==="#"){if(s===4){if(1>=s)return A.b(a,1)
r=a[1]
if(2>=s)return A.b(a,2)
q=a[2]
if(3>=s)return A.b(a,3)
p=a[3]
a="#"+r+r+q+q+p+p}s=a.length
if(s===7||s===9){o=A.lq(B.c.G(a,1,7),16)
return new A.d((o|(s===9?A.lq(B.c.G(a,7,9),16):255)<<24)>>>0)}}if(B.c.a3(a.toLowerCase(),"rgb")){n=A.px(a)
if(n==null)A.Q(A.jv(a,e,"Invalid CSS rgb/rgba color syntax"))
s=n.a
r=A.j2(s[3],!1)
q=A.j2(s[2],!1)
p=A.j2(s[1],!1)
return A.eZ(A.j2(s[0],!0),r,q,p)}if(B.c.a3(a.toLowerCase(),"hsl")){n=A.pw(a)
if(n==null)A.Q(A.jv(a,e,"Invalid CSS hsl/hsla color syntax"))
s=n.a
m=B.f.al(A.j3(s[1])/360,1)
l=B.f.a8(A.j3(s[3]),0,100)/100
k=B.f.a8(A.j3(s[2]),0,100)/100
j=A.oG(s[0])
i=1
h=0
if(m<0.16666666666666666)g=m*6
else{g=1
if(m<0.3333333333333333)i=2-m*6
else if(m<0.5){h=m*6-2
i=0}else if(m<0.6666666666666666){g=4-m*6
i=0
h=1}else{s=m*6
if(m<0.8333333333333334){i=s-4
h=1}else h=6-s
g=0}}return A.eZ(j,A.jV(i,l,k),A.jV(g,l,k),A.jV(h,l,k))}f=B.dH.j(0,a)
if(f!=null)return f
return null},
e6(a){var s,r,q,p,o,n,m,l=t.N,k=A.D(l,l)
for(l=J.aj(t.E.a(a));l.p();){s=l.gB()
r=B.c.K(s.b)
if(s.f$==null)s.an()
s=s.f$
s.toString
if(s==="style")for(s=r.split(";"),q=s.length,p=0;p<q;++p){o=s[p]
if(o.length===0)continue
n=o.split(":")
if(1>=n.length)return A.b(n,1)
m=B.c.K(n[1])
if(m==="inherit")continue
k.C(0,B.c.K(n[0]),m)}else if(r!=="inherit")k.C(0,s,r)}return k},
er(a,a0,a1,a2){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c=this,b=null
t.e.a(a)
s=a.j(0,"stroke")
r=a.j(0,"stroke-opacity")
if(r!=null){q=A.aa(r,!1)
q.toString
p=B.f.a8(q,0,1)}else p=b
if(a0!=null)p=p==null?a0:p*a0
o=a.j(0,"stroke-linecap")
n=a.j(0,"stroke-linejoin")
m=a.j(0,"stroke-miterlimit")
l=a.j(0,"stroke-width")
k=a.j(0,"stroke-dasharray")
j=a.j(0,"stroke-dashoffset")
q=s==null
i=q?o:s
if(i==null)i=n
if(i==null)i=m
if(i==null)i=l
h=i==null?k:i
if((h==null?j:h)==null)return b
q=q?b:B.c.a3(s,"url")
if(q===!0){g=c.z.I(0,s)?!0:b
f=s
e=B.M}else{e=c.b1(s,"stroke",a2)
g=b
f=g}q=s==="none"?B.E:new A.bt(!1,e)
i=c.em(o,b)
d=c.a
return new A.eg(c.f,q,f,c.eq(n,b),i,A.aa(m,!1),A.a0(l,b,d,!0),c.eo(k),A.a0(j,b,d,!1),g,p)},
ep(a,b,c,d){var s,r,q,p,o,n,m=this,l=null
t.e.a(a)
s=a.j(0,"fill")
if(s==null)s=""
r=a.j(0,"fill-opacity")
if(r!=null){q=A.aa(r,!1)
q.toString
p=B.f.a8(q,0,1)}else p=l
if(b!=null)p=p==null?b:p*b
if(B.c.a3(s,"url")){o=m.z.I(0,s)?!0:l
return new A.cX(m.f,B.b0,p,s,o)}n=m.b1(s,"fill",d)
q=n==null?l:B.e.Y(n.a,24)
if((q==null?255:q)!==255){q=n.a
p=B.e.Y(q,24)/255
n=A.dl(q>>>16&255,q>>>8&255,q&255,1)}q=s==="none"?B.E:new A.bt(!1,n)
return new A.cX(m.f,q,p,l,l)},
bc(a,b){var s
if(b==null)return null
s=B.c.K(b)
if(B.c.I(s,$.lT()))throw A.f(A.jO('A list of values for "'+a+'" is not supported: "'+s+'"'))
return s}}
A.h7.prototype={
dO(a){return this.a.j(0,a)},
dQ(a){return this.d.j(0,a)},
dN(a){var s,r={},q=this.c.j(0,a)
if(q==null)return A.h([],t.hu)
s=A.h([],t.p9)
r.a=null
J.mw(q,new A.iI(r,this,s,A.by(t.N)))
r=t.nQ
r=A.al(new A.b1(s,t.k8.a(new A.iH()),r),r.h("X.E"))
r.$flags=1
return r},
b2(a){var s,r
if(a.P("fill")!=null){s=a.P("fill")
s.toString
if(B.c.a3(s,"url")&&a.z.I(0,s))return s}if(a.P("stroke")!=null){r=a.P("stroke")
r.toString
if(B.c.a3(r,"url")&&a.z.I(0,r))return r}return null},
eO(a,b){J.bN(this.r.bk(a,new A.iF()),b)},
cQ(a,b){var s,r,q=this.b,p=a.a
if(q.ah(p))return
q.C(0,p,a)
if(b!=null){b="url("+b+")"
s=q.j(0,b)
if(s!=null)q.C(0,p,a.bK(s))
else this.eO(b,a)}else{p=this.r.a4(0,p)
p=J.aj(p==null?A.h([],t.cR):p)
while(p.p()){r=p.gB()
q.C(0,r.a,r.bK(a))}}},
eN(a,b){this.c.bk(a,new A.iE(t.j4.a(b)))},
eP(a,b){this.a.bk(a,new A.iG(b))}}
A.iI.prototype={
$1(a){var s,r,q,p=this
t.e1.a(a)
if(a instanceof A.cQ){s=a.d
r=A.h([],t.v)
q=new A.am(r,$)
B.a.m(r,s.a)
q.b=s.b
s=a.b.x
if(s==null)s=B.m
q.b=s
if(p.a.a!=null){r=p.a.a.b
r===$&&A.a2()
r=s!==r
s=r}else s=!1
if(s){p.a.a=q
s=p.c
r=p.a.a
r.toString
B.a.i(s,r)}else if(p.a.a==null){p.a.a=q
s=p.c
r=p.a.a
r.toString
B.a.i(s,r)}else{s=p.a.a
s.toString
B.a.m(s.a,q.dm(!1).a)}}else if(a instanceof A.cF){p.b.e=p.b.e+1
if(p.b.e>1000)throw A.f(A.K(u.b))
s=p.d
r=a.d
if(!s.i(0,r))return
try{p.$1(a.e.$1(r))}finally{p.d.a4(0,r)}}else if(a instanceof A.bz){s=t.dU.a(p)
B.a.a0(a.d,s)}},
$S:30}
A.iH.prototype={
$1(a){return t.jd.a(a).aE()},
$S:31}
A.iF.prototype={
$0(){return A.h([],t.cR)},
$S:32}
A.iE.prototype={
$0(){return this.a},
$S:33}
A.iG.prototype={
$0(){return this.a},
$S:34}
A.hc.prototype={}
A.ef.prototype={
gfU(){var s=this.a.gbO(),r=A.x(s)
return new A.bF(s,r.h("ai(k.E)").a(new A.hZ()),r.h("bF<k.E>"))},
bP(){var s,r=this,q=null,p=r.e
p=p==null?q:new A.eg(p.a,p.b,p.c,p.d,p.e,p.f,p.r,p.w,p.x,p.y,q)
s=r.f
s=s==null?q:new A.cX(s.a,s.b,q,s.d,s.e)
return A.jL(r.z,r.y,r.x,r.d,q,q,s,r.w,q,r.Q,r.at,r.as,r.cx,r.c,r.b,r.fx,q,r.a,p,r.db,r.ax,r.ch,r.ay,r.r,r.CW,r.cy,r.dx)},
bf(a5,a6,a7){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1=this,a2=null,a3=t.N,a4=A.D(a3,a3)
a4.eQ(a5.gfU())
a3=A.mZ(a3,a3)
a3.m(0,a4)
a3.m(0,a1.a)
a4=a3.j(0,"id")
s=a3.j(0,"href")
r=a7==null?a1.r:a7
q=a1.d.br(a5.d)
p=a1.e
if(p==null)p=a2
else{o=a5.e
n=p.a
m=p.b
l=o==null
m=m.br(l?a2:o.b)
k=p.c
if(k==null)k=l?a2:o.c
j=p.d
if(j==null)j=l?a2:o.d
i=p.e
if(i==null)i=l?a2:o.e
h=p.f
if(h==null)h=l?a2:o.f
g=p.r
if(g==null)g=l?a2:o.r
f=p.w
if(f==null)f=l?a2:o.w
e=p.x
if(e==null)e=l?a2:o.x
d=p.y
if(d==null)d=l?a2:o.y
p=p.z
if(p==null)p=l?a2:o.z
p=new A.eg(n,m,k,j,i,h,g,f,e,d,p)}if(p==null)p=a5.e
o=a1.f
if(o==null)o=a2
else{n=a5.f
m=o.a
l=o.b
k=n==null
l=l.br(k?a2:n.b)
j=o.d
if(j==null)j=k?a2:n.d
i=o.e
if(i==null)i=k?a2:n.e
o=o.c
if(o==null)o=k?a2:n.c
i=new A.cX(m,l,o,j,i)
o=i}if(o==null)o=a5.f
n=a1.w
if(n==null)n=a5.w
m=a1.x
if(m==null)m=a5.x
l=a1.y
if(l==null)l=a5.y
k=a1.z
if(k==null)k=a5.z
j=a1.Q
if(j==null)j=a5.Q
i=a1.as
if(i==null)i=a5.as
h=a1.at
if(h==null)h=a5.at
g=a1.ax
if(g==null)g=a5.ax
f=a1.ay
if(f==null)f=a5.ay
e=a1.ch
if(e==null)e=a5.ch
d=a1.db
if(d==null)d=a5.db
c=a1.cx
if(c==null)c=a5.cx
b=a1.CW
if(b==null)b=a5.CW
a=a1.fx
if(a==null)a=a5.fx
a0=a6==null?a1.go:a6
return A.jL(k,l,m,q,a1.dy,a1.fr,o,n,a0,j,h,i,c,s,a4,a,a1.fy,a3,p,d,g,e,f,r,b,a1.cy,a1.dx)},
cV(a,b){return this.bf(a,b,null)},
bJ(a,b){return this.bf(a,null,b)},
be(a){return this.bf(a,null,null)}}
A.hZ.prototype={
$1(a){return B.ea.I(0,t.gc.a(a).a)},
$S:35}
A.eu.prototype={
O(){return"_DoubleOrPercentageUnit."+this.b}}
A.cG.prototype={
aY(a,b){var s,r=this
switch(r.b.a){case 0:s=r.a
break
case 1:s=r.a*a
break
case 2:s=r.a*b
break
default:s=null}return s},
cZ(a){return this.aY(a,16)},
gu(a){return A.G(this.a,this.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.cG&&b.b===this.b&&b.a===this.a}}
A.eg.prototype={
dq(a,b){var s,r,q,p=this,o=null,n=p.b
if(!n.a)s=n.b==null&&p.y==null&&p.c==null||p.r===0
else s=!0
if(s)return o
if(p.y===!0)return new A.cW(B.p,o,p.e,p.d,p.f,p.r)
s=p.c
if(s!=null){r=t.U
A.lm(r,r,"T","getGradient")
s=t.hp.a(p.a.b.j(0,s))
q=s==null?o:s.bI(a,b)
if(q==null)return o}else q=o
s=p.z
n=n.b
if(!(s==null)){n=n.a
s=A.dl(n>>>16&255,n>>>8&255,n&255,s)
n=s}s=b.dR(p.r)
if(n==null)n=B.p
return new A.cW(n,q,p.e,p.d,p.f,s)}}
A.cX.prototype={
c_(a,b,c){var s,r,q,p=this,o=null,n=p.b
if(n.a)return o
n=n.b
if(n==null)s=o
else{r=p.c
if(r==null)r=1
n=n.a
r=A.dl(n>>>16&255,n>>>8&255,n&255,r)
s=r}if(s==null)if(c==null)s=o
else{n=p.c
if(n==null)n=1
r=c.a
n=A.dl(r>>>16&255,r>>>8&255,r&255,n)
s=n}if(s==null)return o
if(p.e===!0)return new A.bR(s,o)
n=p.d
if(n!=null){r=t.U
A.lm(r,r,"T","getGradient")
n=t.hp.a(p.a.b.j(0,n))
q=n==null?o:n.bI(a,b)
if(q==null)return o}else q=o
return new A.bR(s,q)},
hf(a,b){return this.c_(a,b,null)},
k(a){var s=this
return"SvgFillAttributes(definitions: "+s.a.k(0)+", color: "+s.b.k(0)+", shaderId: "+A.i(s.d)+", hasPattern: "+A.i(s.e)+", oapctiy: "+A.i(s.c)+")"}}
A.bt.prototype={
br(a){var s,r=this
if(a==null||r.a)return r
if(a.a&&r.b==null)return B.E
s=r.b
return new A.bt(!1,s==null?a.b:s)},
k(a){var s
if(this.a)s='"none"'
else{s=this.b
s=s==null?null:s.k(0)
if(s==null)s="null"}return s}}
A.cn.prototype={}
A.fz.prototype={
dr(a,b){var s,r,q,p=t.O
p.a(b)
s=a.ac(b)
r=A.h([],t.hu)
for(q=J.aj(a.b.$1(a.c));q.p();)r.push(q.gB().aj(s))
if(r.length===0)return a.d.D(this,b,t.A,p)
return new A.fw(r,a.d.D(this,b,t.A,p))},
dv(a,b){var s,r,q,p,o,n,m,l=this,k=t.O
k.a(b)
if(++l.w>1000)throw A.f(A.K(u.b))
o=l.e
n=a.b
if(!o.i(0,n))return a.c.D(l,b,t.A,k)
try{s=a.e.$1(n)
if(s==null){k=a.c.D(l,b,t.A,k)
return k}m=t.A
r=a.c.D(l,b,m,k)
q=a.ac(b)
p=s.D(l,q,m,k)
k=s.b
return new A.fx(p,r,a.d,k.fx)}finally{o.a4(0,n)}},
dw(a,b){var s,r,q,p,o,n,m,l=this,k=a.ac(t.O.a(b)),j=a.b.go
if(j!=null)s=l.a.$1(j)
else s=null
if(s!=null&&s.a.length!==0){r=s.a
if(r.length===1)return l.eF(a,k,B.a.gT(r))
q=a.d2()
p=A.h([],t._)
for(o=r.length,n=q!=null,m=0;m<r.length;r.length===o||(0,A.z)(r),++m)B.a.i(p,l.cG(a,k,r[m],n))
if(n)return A.jK(B.k,p,q)
return A.b3(B.k,p,null)}return l.eG(a,k)},
cG(a,a0,a1,a2){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e=this,d=null,c=a1.d,b=c===0&&a1.e===0?a0:a0.ak(c,a1.e)
c=a1.b
s=c>0||a1.c>0
r=e.c
if(!a1.a){j=r
j=j==null?d:j.a
j=j===!0}else j=!0
e.c=new A.az(j,0,0,0,0)
try{i=a.b
q=a2?i.bP():i
if(a2)if(s){j=a0.gbn()
h=a0.gbo()
c=new A.aF(B.w,d,B.N,c*j,a1.c*h)
g=c}else g=d
else{c=s?c*a0.gbn():d
g=a.d3(c,s?a1.c*a0.gbo():d)}p=g
o=null
c=t._
if(p==null){n=A.h([],c)
for(l=a.d,c=l.length,j=t.A,h=t.O,f=0;f<l.length;l.length===c||(0,A.z)(l),++f){m=l[f]
J.bN(n,m.V(q).D(e,b,j,h))}o=A.b3(B.k,n,B.h)}else{l=A.h([],c)
for(n=a.d,c=n.length,j=t.A,h=t.O,f=0;f<n.length;n.length===c||(0,A.z)(n),++f){k=n[f]
J.bN(l,k.V(q.bP()).D(e,b,j,h))}o=A.jK(B.k,l,p)}n=o
return n}finally{e.c=r}},
eF(a,b,c){return this.cG(a,b,c,!1)},
eG(a,b){var s,r,q,p,o,n,m,l=a.d2()
if(l==null){s=A.h([],t._)
for(r=a.d,q=r.length,p=a.b,o=t.A,n=t.O,m=0;m<r.length;r.length===q||(0,A.z)(r),++m)s.push(r[m].V(p).D(this,b,o,n))
return A.b3(B.k,s,B.h)}s=A.h([],t._)
for(r=a.d,q=r.length,p=a.b,o=t.A,n=t.O,m=0;m<r.length;r.length===q||(0,A.z)(r),++m)s.push(r[m].V(p.bP()).D(this,b,o,n))
return A.jK(B.k,s,l)},
dz(a,b){var s,r,q,p,o,n=this,m=a.b,l=t.O.a(b).a_(m.r),k=a.d,j=k.aj(l),i=m.w,h=j.dL(i==null?k.b:i),g=k.bL(),f=h.bL(),e=m.go
if(e!=null)s=n.a.$1(e)
else s=null
if(s!=null&&s.a.length!==0){r=a.b_(g,l)
if(r==null)return B.u
m=s.a
if(m.length===1)return n.bB(a,r,l,h,f,B.a.gT(m))
q=A.h([],t._)
for(k=m.length,p=0;p<m.length;m.length===k||(0,A.z)(m),++p)B.a.i(q,n.bB(a,r,l,h,f,m[p]))
return A.b3(B.k,q,null)}m=n.c
if(m!=null)m=m.a||m.b>0||m.c>0
else m=!1
if(m){r=a.b_(g,l)
if(r==null)return B.u
m=n.c
m.toString
return n.bB(a,r,l,h,f,m)}o=a.b_(g,l)
if(o!=null)return n.cH(a,o,h,f)
return B.u},
bB(a,b,c,d,e,f){var s,r,q,p,o=f.d,n=o===0
if(n&&f.e===0)s=d
else{r=a.d
o=r.aj(c.ak(o,f.e))
q=a.b.w
s=o.dL(q==null?r.b:q)}p=n&&f.e===0?e:s.bL()
return this.cH(a,this.cj(b,f,c),s,p)},
cH(a,b,c,d){var s,r,q=null,p=a.b,o=p.e
if((o==null?q:o.w)!=null){s=A.h([],t._)
r=A.b3(p,s,q)
p=b.c
if(p!=null)B.a.i(s,new A.cT(new A.aF(b.a,q,p,b.d,b.e),d,c))
p=b.b
if(p!=null){o=o.w
o.toString
B.a.i(s,new A.cT(new A.aF(b.a,p,q,b.d,b.e),d,c.fh(o)))}return r}return new A.cT(b,d,c)},
dK(b5,b6){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,b0,b1,b2,b3=this,b4=t.O
b4.a(b6)
s=b5.ac(b6)
r=b3.x
q=null
a4=b5.b
a5=a4.go
if(a5!=null)q=b3.a.$1(a5)
if(q!=null&&q.a.length!==0){if(q.a.length===1){p=B.a.gT(q.a)
o=b3.c
if(!p.a){a6=o
a6=a6==null?null:a6.a
a6=a6===!0}else a6=!0
b3.c=new A.az(a6,p.b,p.c,0,0)
try{n=b6.ak(p.d,p.e)
m=b5.ac(n)
a6=b3.b
a6===$&&A.a2()
l=b5.bN(a6,n,r)
b3.x=l
k=A.h([],t._)
for(a6=b5.d,a7=a6.length,a8=t.A,a9=0;a9<a6.length;a6.length===a7||(0,A.z)(a6),++a9){j=a6[a9]
J.bN(k,j.V(a4).D(b3,m,a8,b4))}i=k
return new A.cU(l,i)}finally{b3.c=o
b3.x=r}}k=t._
h=A.h([],k)
g=b3.c
try{for(a6=q.a,a7=a6.length,a8=b5.d,b0=t.A,a9=0;a9<a6.length;a6.length===a7||(0,A.z)(a6),++a9){f=a6[a9]
if(!f.a){b1=g
b1=b1==null?null:b1.a
b1=b1===!0}else b1=!0
b3.c=new A.az(b1,f.b,f.c,0,0)
e=b6.ak(f.d,f.e)
d=b5.ac(e)
b1=b3.b
b1===$&&A.a2()
c=b5.bN(b1,e,r)
b3.x=c
b=A.h([],k)
for(b1=a8.length,b2=0;b2<a8.length;a8.length===b1||(0,A.z)(a8),++b2){a=a8[b2]
J.bN(b,a.V(a4).D(b3,d,b0,b4))}a0=b
J.bN(h,new A.cU(c,a0))}k=A.b3(B.k,h,null)
return k}finally{b3.c=g
b3.x=r}}k=b3.b
k===$&&A.a2()
a1=b5.bN(k,b6,r)
b3.x=a1
try{a2=A.h([],t._)
for(k=b5.d,b=k.length,a6=t.A,a9=0;a9<k.length;k.length===b||(0,A.z)(k),++a9){a3=k[a9]
J.bN(a2,a3.V(a4).D(b3,s,a6,b4))}return new A.cU(a1,a2)}finally{b3.x=r}},
dJ(a,b){var s,r,q,p,o,n,m,l,k,j
t.O.a(b)
s=this.b
s===$&&A.a2()
r=a.b_(s,b)
s=a.d
q=a.b
p=q.db
if(p==null)p=0
o=q.as
if(o==null)o=B.O
n=q.at
if(n==null)n=16
m=q.ax
if(m==null)m=B.ax
l=q.ay
if(l==null)l=B.aw
k=q.ch
if(k==null)k=B.p
j=new A.ei(s,p,n,q.Q,o,m,l,k)
if(r==null||B.c.K(s).length===0)return B.u
s=this.c
if(s!=null)q=s.a||s.b>0||s.c>0
else q=!1
if(q)return new A.e_(j,this.cj(r,s,b))
return new A.e_(j,r)},
ce(a){var s,r,q,p,o,n=a.b
if(n==null)return a
s=this.d
if(s.ah(a)){n=s.j(0,a)
n.toString
return n}r=A.U(n)
q=r.h("b1<1,d>")
p=A.al(new A.b1(n,r.h("d(1)").a(new A.hW()),q),q.h("X.E"))
if(a instanceof A.bg)o=new A.bg(a.r,a.w,a.a,p,a.c,a.d,a.e,a.f)
else o=a instanceof A.bi?new A.bi(a.r,a.w,a.x,a.a,p,a.c,a.d,a.e,a.f):a
s.C(0,a,o)
return o},
cj(a,b,c){var s,r,q,p,o,n,m,l,k=null,j=b.b,i=j>0||b.c>0
if(!b.a){s=this.c
s=s==null?k:s.a
r=s===!0}else r=!0
if(r){s=a.c
if(s!=null){q=A.eZ(B.e.Y(s.a.a,24),0,0,0)
s=s.b
s=s!=null?this.ce(s):k
s=new A.bR(q,s)}else s=k}else s=a.c
if(r){q=a.b
if(q!=null){p=A.eZ(B.e.Y(q.a.a,24),0,0,0)
o=q.b
o=o!=null?this.ce(o):k
n=q.f
m=q.c
l=q.d
q=q.e
q=new A.cW(p,o,m,l,q,n)}else q=k}else q=a.b
j=i?j*c.gbn():k
p=i?b.c*c.gbo():k
return new A.aF(a.a,q,s,j,p)},
bm(a,b){var s,r,q,p,o,n,m,l,k,j=t.O
j.a(b)
s=a.r
r=a.w
this.b=new A.ay(0,0,0+s,0+r)
q=a.ac(b)
p=A.h([],t._)
for(o=a.d,n=o.length,m=a.b,l=t.A,k=0;k<o.length;o.length===n||(0,A.z)(o),++k)p.push(o[k].V(m).D(this,q,l,j))
return A.jP(B.k,p,r,B.h,s)},
ds(a,b){var s,r,q,p,o=t.O
o.a(b)
if(++this.w>1000)throw A.f(A.K(u.b))
q=this.f
p=a.d
if(!q.i(0,p))return B.u
try{s=a.e.$1(p)
if(s==null)return B.u
r=s.L(a.b,!0)
o=r.D(this,b,t.A,o)
return o}finally{q.a4(0,p)}},
dt(a,b){t.O.a(b)
return a},
dG(a,b){t.O.a(b)
return a},
dH(a,b){t.O.a(b)
return a},
dE(a,b){t.O.a(b)
return a},
dB(a,b){t.O.a(b)
return a},
dD(a,b){t.O.a(b)
return a},
dI(a,b){t.O.a(b)
return a},
du(a,b){var s,r,q,p,o=a.ac(t.O.a(b)),n=a.b.a,m=n.j(0,"x"),l=A.bq(m==null?"0":m)
m=n.j(0,"y")
s=A.bq(m==null?"0":m)
m=n.j(0,"width")
r=A.dW(m==null?"":m)
n=n.j(0,"height")
q=A.dW(n==null?"":n)
n=r==null
if(n||q==null){b=A.mN(a.d)
if(n)r=b.b
if(q==null)q=b.c}p=new A.ay(l,s,l+r,s+q)
if(o.gd5())return new A.dZ(a.d,a.e,A.oX(o.aD(),p),null)
return new A.dZ(a.d,a.e,p,o)},
dC(a,b){t.O.a(b)
return a},
dA(a,b){var s,r,q,p,o,n,m,l,k,j=this,i=t.O
i.a(b)
if(++j.w>1000)throw A.f(A.K(u.b))
o=j.r
n=a.b
if(!o.i(0,n))return a.c.D(j,b,t.A,i)
try{s=a.d.$1(n)
if(s==null){i=a.c.D(j,b,t.A,i)
return i}m=t.A
r=a.c.D(j,b,m,i)
q=a.ac(b)
p=s.D(j,q,m,i)
i=s.b.cy
i=i==null?null:i.cZ(0)
if(i==null)i=0
m=s.b.dx
m=m==null?null:m.cZ(0)
if(m==null)m=0
l=s.b.CW
l.toString
k=s.b.cx
k.toString
return new A.fy(r,p,i,m,l,k,n,b)}finally{o.a4(0,n)}},
dF(a,b){t.O.a(b)
return a}}
A.hW.prototype={
$1(a){return A.eZ(B.e.Y(t.G.a(a).a,24),0,0,0)},
$S:36}
A.cU.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dH(this,d.a(b))}}
A.e_.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dG(this,d.a(b))}}
A.cT.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dE(this,d.a(b))}}
A.fw.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dB(this,d.a(b))}}
A.fx.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dD(this,d.a(b))}}
A.dZ.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dC(this,d.a(b))}}
A.fy.prototype={
D(a,b,c,d){return c.h("@<0>").l(d).h("P<1,2>").a(a).dF(this,d.a(b))}}
A.az.prototype={
n(a,b){var s,r=this
if(b==null)return!1
if(r!==b)s=b instanceof A.az&&A.aJ(r)===A.aJ(b)&&r.a===b.a&&r.b===b.b&&r.c===b.c&&r.d===b.d&&r.e===b.e
else s=!0
return s},
gu(a){var s=this
return A.G(s.a,s.b,s.c,s.d,s.e,B.b,B.b,B.b,B.b,B.b,B.b)}}
A.ch.prototype={
n(a,b){var s
if(b==null)return!1
if(this!==b)s=b instanceof A.ch&&A.aJ(this)===A.aJ(b)&&A.aA(this.a,b.a,t.dz)
else s=!0
return s},
gu(a){return A.ah(this.a)}}
A.eh.prototype={
n(a,b){var s,r=this
if(b==null)return!1
if(J.kb(b)!==A.aJ(r))return!1
if(b instanceof A.eh){s=b.a
s=s.a===r.a.a&&r.b===b.b&&r.c===b.c}else s=!1
return s},
gu(a){return A.G(this.a,this.b,this.c,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
k(a){return"SvgTheme(currentColor: "+this.a.k(0)+", fontSize: "+A.i(this.b)+", xHeight: "+A.i(this.c)+")"}}
A.P.prototype={}
A.aM.prototype={
gaz(){return"Cannot visit unresolved nodes with "+this.k(0)},
ds(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
dv(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
dr(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
dK(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
dJ(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
du(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))},
dA(a,b){A.x(this).h("aM.V").a(b)
throw A.f(A.ad(this.gaz()))}}
A.f_.prototype={
dt(a,b){},
dw(a,b){var s,r,q,p
for(s=a.d,r=s.length,q=t.o,p=0;p<s.length;s.length===r||(0,A.z)(s),++p)s[p].D(this,b,q,q)},
dz(a,b){},
dB(a,b){var s,r,q,p,o,n,m,l,k,j=null
for(s=a.a,r=s.length,q=this.a,p=q.b,o=t.V,n=q.r,m=a.b,l=t.o,k=0;k<s.length;s.length===r||(0,A.z)(s),++k){B.a.i(n,new A.av(j,B.d7,q.a6(s[k],p,o),j,j,j))
m.D(this,b,l,l)
B.a.i(n,B.x)}},
dD(a,b){var s=this.a,r=a.c
s.bG(new A.aF(r==null?B.w:r,null,B.N,null,null))
r=t.o
a.b.D(this,b,r,r)
if(a.d===B.an)s.bG(B.dV)
else B.a.i(s.r,B.dd)
a.a.D(this,b,r,r)
s=s.r
B.a.i(s,B.x)
B.a.i(s,B.x)},
dE(a,b){this.a.eR(a.c,a.a,null,this.d)},
dH(a,b){var s=null,r=this.a
B.a.i(r.r,new A.av(s,B.dc,r.a6(a.a,r.y,t.B),s,s,s))
B.a.a0(a.b,t.dU.a(new A.hw(this,b)))},
dG(a,b){var s=this.a,r=this.d,q=s.a6(a.b,s.a,t.Z),p=s.a6(a.a,s.c,t.x),o=r!=null,n=o?s.w.j(0,r):null
r=o?s.x.j(0,r):null
B.a.i(s.r,new A.av(null,B.d9,p,q,n,r))},
bm(a,b){var s,r,q,p
this.b=a.r
this.c=a.w
for(s=a.d,r=s.length,q=t.o,p=0;p<s.length;s.length===r||(0,A.z)(s),++p)s[p].D(this,b,q,q)},
dI(a,b){var s,r,q,p,o=this.a
o.bG(a.r)
for(s=a.d,r=s.length,q=t.o,p=0;p<s.length;s.length===r||(0,A.z)(s),++p)s[p].D(this,b,q,q)
B.a.i(o.r,B.x)},
dC(a,b){var s=null,r=this.a
B.a.i(r.r,new A.av(s,B.da,r.a6(new A.f3(r.a6(new A.f5(a.a,a.b.a),r.d,t.z),a.c,a.d),r.e,t.q),s,s,s))},
dF(a,b){var s=this,r=s.a,q=a.r,p=r.r
B.a.i(p,new A.av(null,B.db,r.a6(q,r.w,t.K),null,null,r.a6(new A.dS(a.c,a.d,a.e,a.f,a.w),r.x,t.l)))
r=t.o
a.b.D(s,b,r,r)
B.a.i(p,B.x)
s.d=q
a.a.D(s,b,r,r)
s.d=null}}
A.hw.prototype={
$1(a){var s=t.o
t.A.a(a).D(this.a,this.b,s,s)},
$S:37}
A.h2.prototype={}
A.fQ.prototype={
gu(a){var s=this
return A.G(s.a,s.b,A.ah(s.x),A.ah(s.c),A.ah(s.d),A.ah(s.e),A.ah(s.f),A.ah(s.z),A.ah(s.r),A.ah(s.w),A.ah(s.y))},
n(a,b){var s=this
if(b==null)return!1
return b instanceof A.fQ&&b.a===s.a&&b.b===s.b&&A.aA(b.x,s.x,t.l)&&A.aA(b.c,s.c,t.Z)&&A.aA(b.d,s.d,t.V)&&A.aA(b.e,s.e,t.d6)&&A.aA(b.f,s.f,t.x)&&A.aA(b.z,s.z,t.fB)&&A.aA(b.r,s.r,t.z)&&A.aA(b.w,s.w,t.q)&&A.aA(b.y,s.y,t.B)},
k(a){return"VectorInstructions("+A.i(this.a)+", "+A.i(this.b)+")"}}
A.aW.prototype={
O(){return"DrawCommandType."+this.b}}
A.av.prototype={
gu(a){var s=this
return A.G(s.b,s.c,s.d,s.a,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.av&&b.b===this.b&&b.c==this.c&&b.d==this.d},
k(a){var s=this,r="DrawCommand("+s.b.k(0),q=s.c
if(q!=null)r+=", objectId: "+A.i(q)
q=s.d
if(q!=null)r+=", paintId: "+A.i(q)
q=s.e
if(q!=null)r+=", patternId: "+A.i(q)
q=s.f
r=(q!=null?r+(", patternDataId: "+A.i(q)):r)+")"
return r.charCodeAt(0)==0?r:r}}
A.fh.prototype={
k(a){var s=this
return"[0] "+s.b3(0).k(0)+"\n[1] "+s.b3(1).k(0)+"\n[2] "+s.b3(2).k(0)+"\n[3] "+s.b3(3).k(0)+"\n"},
n(a,b){var s,r,q
if(b==null)return!1
if(b instanceof A.fh){s=this.a
r=s[0]
q=b.a
s=r===q[0]&&s[1]===q[1]&&s[2]===q[2]&&s[3]===q[3]&&s[4]===q[4]&&s[5]===q[5]&&s[6]===q[6]&&s[7]===q[7]&&s[8]===q[8]&&s[9]===q[9]&&s[10]===q[10]&&s[11]===q[11]&&s[12]===q[12]&&s[13]===q[13]&&s[14]===q[14]&&s[15]===q[15]}else s=!1
return s},
gu(a){return A.ah(this.a)},
b3(a){var s,r=new Float32Array(4),q=this.a
if(!(a<16))return A.b(q,a)
r[0]=q[a]
s=4+a
if(!(s<16))return A.b(q,s)
r[1]=q[s]
s=8+a
if(!(s<16))return A.b(q,s)
r[2]=q[s]
s=12+a
if(!(s<16))return A.b(q,s)
r[3]=q[s]
return new A.fP(r)},
bZ(a){var s=Math.cos(a),r=Math.sin(a),q=this.a,p=q[0],o=q[4],n=q[1],m=q[5],l=q[2],k=q[6],j=q[3],i=q[7],h=-r
q.$flags&2&&A.V(q)
q[0]=p*s+o*r
q[1]=n*s+m*r
q[2]=l*s+k*r
q[3]=j*s+i*r
q[4]=p*h+o*s
q[5]=n*h+m*s
q[6]=l*h+k*s
q[7]=j*h+i*s},
c3(a,b,c,d){var s=this.a,r=s[0]
s.$flags&2&&A.V(s)
s[0]=r*a
s[1]=s[1]*a
s[2]=s[2]*a
s[3]=s[3]*a
s[4]=s[4]*b
s[5]=s[5]*b
s[6]=s[6]*b
s[7]=s[7]*b
s[8]=s[8]*c
s[9]=s[9]*c
s[10]=s[10]*c
s[11]=s[11]*c
s[12]=s[12]*d
s[13]=s[13]*d
s[14]=s[14]*d
s[15]=s[15]*d},
c5(){var s=this.a
s.$flags&2&&A.V(s)
s[0]=1
s[1]=0
s[2]=0
s[3]=0
s[4]=0
s[5]=1
s[6]=0
s[7]=0
s[8]=0
s[9]=0
s[10]=1
s[11]=0
s[12]=0
s[13]=0
s[14]=0
s[15]=1}}
A.fP.prototype={
k(a){var s=this.a
return"["+A.i(s[0])+","+A.i(s[1])+","+A.i(s[2])+","+A.i(s[3])+"]"},
n(a,b){var s,r,q
if(b==null)return!1
if(b instanceof A.fP){s=this.a
r=s[3]
q=b.a
s=r===q[3]&&s[2]===q[2]&&s[1]===q[1]&&s[0]===q[0]}else s=!1
return s},
gu(a){return A.ah(this.a)},
gq(a){var s=this.a,r=s[3],q=s[2],p=s[1]
s=s[0]
return Math.sqrt(r*r+q*q+p*p+s*s)}}
A.ae.prototype={
k(a){var s,r=this,q=r.a
if(q!=null){s=r.b.c
s="PUBLIC "+s+q+s
q=s}else q="SYSTEM"
s=r.d.c
s=q+" "+s+r.c+s
return s.charCodeAt(0)==0?s:s},
gu(a){return A.G(this.c,this.a,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.ae&&this.a==b.a&&this.c===b.c}}
A.fV.prototype={
fl(a){var s=a.length
if(s>1&&a[0]==="#"){if(s>2){s=a[1]
s=s==="x"||s==="X"}else s=!1
if(s)return this.cl(B.c.X(a,2),16)
else return this.cl(B.c.X(a,1),10)}else return B.dF.j(0,a)},
cl(a,b){var s=A.kx(a,b)
if(s==null||s<0||1114111<s)return null
return A.bB(s)},
fL(a,b){switch(b.a){case 0:return A.k4(a,$.mk(),t.jt.a(t.r.a(A.p8())),null)
case 1:return A.k4(a,$.mc(),t.jt.a(t.r.a(A.p7())),null)}}}
A.iV.prototype={
$1(a){return"&#x"+B.e.c1(A.ba(a),16).toUpperCase()+";"},
$S:12}
A.bZ.prototype={
d4(a){var s,r,q,p,o=B.c.Z(a,"&",0)
if(o<0)return a
s=B.c.G(a,0,o)
for(;;o=p){++o
r=A.ol(a,o)
if(o<r){q=this.fl(B.c.G(a,o,r))
if(q!=null){s+=q
o=r+1}else s+="&"}else s+="&"
p=B.c.Z(a,"&",o)
if(p===-1){s+=B.c.X(a,o)
break}s+=B.c.G(a,o,p)}return s.charCodeAt(0)==0?s:s}}
A.N.prototype={
O(){return"XmlAttributeType."+this.b}}
A.bG.prototype={
O(){return"XmlNodeType."+this.b}}
A.fY.prototype={}
A.is.prototype={
gct(){var s,r,q=this,p=q.y$
if(p===$){q.gJ(q)
q.gbY()
s=A.ks(q.gJ(q),q.gbY())
r=A.h([s.b,s.a],t.t)
q.y$!==$&&A.hs()
q.y$=r
p=r}return p},
gfZ(){var s,r,q,p,o=this
o.gJ(o)
o.gbY()
s=o.w$
if(s===$){r=o.gct()[0]
o.w$!==$&&A.hs()
o.w$=r
s=r}q=o.x$
if(q===$){r=o.gct()[1]
o.x$!==$&&A.hs()
o.x$=r
q=r}p=" at "+s+":"+q
return p}}
A.h0.prototype={
k(a){return"XmlParserException: "+this.a+this.gfZ()},
$ibT:1,
gJ(a){return this.b},
gbY(){return this.c}}
A.hl.prototype={}
A.fU.prototype={
j(a,b){var s,r,q,p,o=this
o.$ti.c.a(b)
s=o.c
if(!s.ah(b)){s.C(0,b,o.a.$1(b))
for(r=o.b,q=A.x(s).h("W<1>");s.a>r;){p=new A.W(s,q).gE(0)
if(!p.p())A.Q(A.b_())
s.a4(0,p.gB())}}s=s.j(0,b)
s.toString
return s}}
A.cZ.prototype={
A(a){var s,r=a.a,q=a.b,p=r.length,o=q<p?B.c.Z(r,this.a,q):p
p=o===-1?p:o
if(p-q<this.b)return new A.u("Unable to parse character data.",r,q)
else{s=B.c.G(r,q,p)
return new A.B(s,r,p,t.y)}},
t(a,b){var s=a.length,r=b<s?B.c.Z(a,this.a,b):s
s=r===-1?s:r
return s-b<this.b?-1:s}}
A.h_.prototype={
A(a){var s,r=a.a,q=a.b,p=this.t(r,q)
if(p<0)s=new A.u(this.a,r,q)
else{s=B.c.G(r,q,p)
s=new A.B(s,r,p,t.y)}return s},
t(a,b){var s,r,q,p,o=a.length
if(b>=o)return-1
if(!(b>=0))return A.b(a,b)
s=a.charCodeAt(b)
if(s<128){r=$.k6()
if(!(s<r.length))return A.b(r,s)
if((r[s]&1)===0)return-1;++b}else{b=$.k8().t(a,b)
if(b<0)return-1}while(b<o){if(!(b>=0))return A.b(a,b)
q=a.charCodeAt(b)
if(q<128){r=$.k6()
if(!(q<r.length))return A.b(r,q)
if((r[q]&2)===0)break;++b}else{p=$.k7().t(a,b)
if(p<0)break
b=p}}return b}}
A.iW.prototype={
$0(){var s,r,q,p=new Uint8Array(128)
for(s=0;s<128;++s){r=A.bB(s)
q=$.k8()
if(q.t(r,0)>=0){q=p[s]
if(!(s<128))return A.b(p,s)
p[s]=q|1}q=$.k7()
if(q.t(r,0)>=0){q=p[s]
if(!(s<128))return A.b(p,s)
p[s]=q|2}}return p},
$S:38}
A.fT.prototype={
cT(a,b,c,d){t.g.a(a)
if(this.f){a.b$=c
a.c$=d}this.ei(a,b,c)},
eV(a){return this.cT(a,null,null,null)},
d_(a,b){},
fe(){return this.d_(null,null)},
ei(a,b,c){var s,r
A:{if(a instanceof A.L){if(!a.r)B.a.i(this.x,a)
break A}if(a instanceof A.T){s=this.x
r=s.length
if(r!==0){if(0>=r)return A.b(s,-1)
s.pop()}}}}}
A.it.prototype={}
A.iu.prototype={}
A.ep.prototype={
gda(){if(this.f$==null)this.an()
var s=this.f$
s.toString
return s},
an(){var s=A.pY(this.gbW())
this.e$=s.b
this.f$=s.a}}
A.fZ.prototype={}
A.hh.prototype={
cP(a){var s,r,q,p,o,n,m,l
for(s=J.aj(t.E.a(a)),r=this.a,q=r.$ti.c,p=this.b;s.p();){o=s.gB()
q.a(" ")
n=r.a
n.$1(" ")
n.$1(q.a(o.a))
n.$1(q.a("="))
m=o.b
o=o.c
l=o.c
n.$1(q.a(l+p.fL(m,o)+l))}},
$ihY:1}
A.hn.prototype={}
A.J.prototype={
k(a){var s,r=new A.bj("")
B.a.a0(t.iF.a(A.h([this],t.pp)),new A.hh(t.i3.a(new A.dn(r.ghl(),t.nP)),B.a7).ghj())
s=r.a
return s.charCodeAt(0)==0?s:s}}
A.hi.prototype={}
A.hj.prototype={}
A.hk.prototype={}
A.aH.prototype={
ao(a){var s=a.a,r=s.$ti.c
r.a("<![CDATA[")
s=s.a
s.$1("<![CDATA[")
s.$1(r.a(this.e))
s.$1(r.a("]]>"))
return null},
gu(a){return A.G(B.eW,this.e,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.aH&&b.e===this.e}}
A.b7.prototype={
ao(a){var s=a.a,r=s.$ti.c
r.a("<!--")
s=s.a
s.$1("<!--")
s.$1(r.a(this.e))
s.$1(r.a("-->"))
return null},
gu(a){return A.G(B.eZ,this.e,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.b7&&b.e===this.e}}
A.aP.prototype={
ao(a){var s=a.a,r=s.$ti.c
r.a("<?xml")
s=s.a
s.$1("<?xml")
a.cP(this.e)
s.$1(r.a("?>"))
return null},
gu(a){return A.G(B.f_,B.B.d8(this.e),B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.aP&&B.B.d6(b.e,this.e)}}
A.b8.prototype={
ao(a){var s,r,q=a.a,p=q.$ti.c
p.a("<!DOCTYPE")
q=q.a
q.$1("<!DOCTYPE")
p.a(" ")
q.$1(" ")
q.$1(p.a(this.e))
s=this.f
if(s!=null){q.$1(" ")
q.$1(p.a(s.k(0)))}r=this.r
if(r!=null){q.$1(" ")
q.$1(p.a("["))
q.$1(p.a(r))
q.$1(p.a("]"))}q.$1(p.a(">"))
return null},
gu(a){return A.G(B.f0,this.e,this.f,this.r,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.b8&&this.e===b.e&&J.a4(this.f,b.f)&&this.r==b.r}}
A.T.prototype={
ao(a){var s=a.a,r=s.$ti.c
r.a("</")
s=s.a
s.$1("</")
s.$1(r.a(this.e))
s.$1(r.a(">"))
return null},
gu(a){return A.G(B.ay,this.e,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.T&&b.e===this.e},
gbW(){return this.e}}
A.he.prototype={}
A.b9.prototype={
ao(a){var s,r=a.a,q=r.$ti.c
q.a("<?")
r=r.a
r.$1("<?")
r.$1(q.a(this.e))
s=this.f
if(s.length!==0){r.$1(q.a(" "))
r.$1(q.a(s))}r.$1(q.a("?>"))
return null},
gu(a){return A.G(B.eX,this.f,this.e,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.b9&&b.e===this.e&&b.f===this.f}}
A.L.prototype={
ao(a){var s=a.a,r=s.$ti.c
r.a("<")
s=s.a
s.$1("<")
s.$1(r.a(this.e))
a.cP(this.f)
if(this.r)s.$1(r.a("/>"))
else s.$1(r.a(">"))
return null},
gu(a){return A.G(B.ay,this.e,this.r,B.B.d8(this.f),B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.L&&b.e===this.e&&b.r===this.r&&B.B.d6(b.f,this.f)},
gbW(){return this.e}}
A.hm.prototype={}
A.bH.prototype={
gF(){var s,r=this,q=r.r
if(q===$){s=r.f.d4(A.dc(r.e))
r.r!==$&&A.hs()
r.r=s
q=s}return q},
ao(a){var s=a.a,r=s.$ti.c.a(A.k4(this.gF(),$.mm(),t.jt.a(t.r.a(A.p9())),null))
s.a.$1(r)
return null},
gu(a){return A.G(B.eY,this.gF(),B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.bH&&b.gF()===this.gF()},
$ieq:1}
A.fW.prototype={
gE(a){var s=new A.fT(!1,!1,!1,!1,!1,this.w,!1,!1,A.h([],t.oi),A.D(t.w,t.fi))
return new A.dR($.mr().j(0,this.b),this.a,s.geU(),new A.i8(),s.gfd(),t.nV)}}
A.i8.prototype={
$1(a){throw A.f(A.ni(a.e,a.a,a.b))},
$S:41}
A.fX.prototype={
fR(){var s=this,r=s.gfa(),q=s.gdU(),p=s.gfM(),o=s.gd0(),n=s.gf8(),m=s.gfi(),l=s.gdh(),k=s.gfn()
return A.bs(A.h([new A.n(r,B.d,r,t.br),new A.n(q,B.d,q,t.d8),new A.n(p,B.d,p,t.gV),new A.n(o,B.d,o,t.dE),new A.n(n,B.d,n,t.eM),new A.n(m,B.d,m,t.cB),new A.n(l,B.d,l,t.hN),new A.n(k,B.d,k,t.i8)],t.dy),A.pd(),t.g)},
fb(){return A.ca(new A.cZ("<",1),new A.ig(this),!1,t.N,t.hO)},
dV(){var s=this.ga9(),r=t.h,q=this.gcY(),p=this.gaT(),o=t.N,n=t.E
return A.kz(A.lL(A.A("<"),new A.n(s,B.d,s,r),new A.n(q,B.d,q,t.mD),new A.n(p,B.d,p,r),A.bs(A.h([A.A(">"),A.A("/>")],t.ig),A.pe(),o),o,o,n,o,o),new A.ir(),o,o,n,o,o,t.l3)},
f7(){var s=this.geX()
return A.jG(new A.n(s,B.d,s,t.jk),0,9007199254740991,t.fw)},
eY(){var s=this,r=s.gaS(),q=t.h,p=s.ga9(),o=s.geZ(),n=t.N,m=t.R
return A.ce(A.aT(new A.n(r,B.d,r,q),new A.n(p,B.d,p,q),new A.n(o,B.d,o,t.M),n,n,m),new A.id(s),n,n,m,t.fw)},
f_(){var s=this.gaT(),r=t.h,q=this.gaA(),p=t.N,o=t.R
return new A.b2(B.e6,A.hR(A.jq(new A.n(s,B.d,s,r),A.A("="),new A.n(s,B.d,s,r),new A.n(q,B.d,q,t.M),p,p,p,o),new A.i9(),p,p,p,o,o),t.bQ)},
f0(){var s=this.gf1(),r=t.M,q=this.gf5(),p=this.gf3()
return A.bs(A.h([new A.n(s,B.d,s,r),new A.n(q,B.d,q,r),new A.n(p,B.d,p,r)],t.ge),null,t.R)},
f2(){var s=t.N
return A.ce(A.aT(A.A('"'),new A.cZ('"',0),A.A('"'),s,s,s),new A.ia(),s,s,s,t.R)},
f6(){var s=t.N
return A.ce(A.aT(A.A("'"),new A.cZ("'",0),A.A("'"),s,s,s),new A.ic(),s,s,s,t.R)},
f4(){var s=this.ga9()
return A.ca(new A.n(s,B.d,s,t.h),new A.ib(),!1,t.N,t.R)},
fN(){var s=this.ga9(),r=t.h,q=this.gaT(),p=t.N
return A.hR(A.jq(A.A("</"),new A.n(s,B.d,s,r),new A.n(q,B.d,q,r),A.A(">"),p,p,p,p),new A.io(),p,p,p,p,t.cW)},
ff(){var s=A.A("<!--"),r=A.aK(B.n,"input expected",!1),q=t.N
return A.ce(A.aT(s,new A.bS('"-->" expected',new A.aw(A.A("-->"),0,9007199254740991,r,t.k)),A.A("-->"),q,q,q),new A.ih(),q,q,q,t.oI)},
f9(){var s=A.A("<![CDATA["),r=A.aK(B.n,"input expected",!1),q=t.N
return A.ce(A.aT(s,new A.bS('"]]>" expected',new A.aw(A.A("]]>"),0,9007199254740991,r,t.k)),A.A("]]>"),q,q,q),new A.ie(),q,q,q,t.mz)},
fj(){var s=this.gcY(),r=this.gaT(),q=t.N,p=t.E
return A.hR(A.jq(A.A("<?xml"),new A.n(s,B.d,s,t.mD),new A.n(r,B.d,r,t.h),A.A("?>"),q,p,q,q),new A.ii(),q,p,q,q,t.ee)},
ha(){var s=A.A("<?"),r=this.ga9(),q=t.h,p=this.gaS(),o=A.aK(B.n,"input expected",!1),n=t.N
return A.hR(A.jq(s,new A.n(r,B.d,r,q),new A.b2("",A.n9(new A.e2(new A.n(p,B.d,p,q),new A.bS('"?>" expected',new A.aw(A.A("?>"),0,9007199254740991,o,t.k)),t.ch),new A.ip(),n,n,n),t.nw),A.A("?>"),n,n,n,n),new A.iq(),n,n,n,n,t.co)},
fo(){var s=this,r=s.gaS(),q=t.h,p=s.ga9(),o=s.gfw(),n=s.gaT(),m=s.gfE(),l=t.N
return A.na(new A.e6(A.A("<!DOCTYPE"),new A.n(r,B.d,r,q),new A.n(p,B.d,p,q),new A.b2(null,A.kD(new A.n(o,B.d,o,t.gp),null,new A.n(r,B.d,r,t.mi),t.u),t.in),new A.n(n,B.d,n,q),new A.b2(null,new A.n(m,B.d,m,q),t.ik),new A.n(n,B.d,n,q),A.A(">"),t.mj),new A.im(),l,l,l,t.bV,l,t.w,l,l,t.dH)},
fz(){var s=this.gfC(),r=t.gp,q=this.gfA()
return A.bs(A.h([new A.n(s,B.d,s,r),new A.n(q,B.d,q,r)],t.em),null,t.u)},
fD(){var s=this.gaS(),r=this.gaA(),q=t.N,p=t.R
return A.ce(A.aT(A.A("SYSTEM"),new A.n(s,B.d,s,t.h),new A.n(r,B.d,r,t.M),q,q,p),new A.ik(),q,q,p,t.u)},
fB(){var s=this.gaS(),r=t.h,q=this.gaA(),p=t.M,o=t.N,n=t.R
return A.kz(A.lL(A.A("PUBLIC"),new A.n(s,B.d,s,r),new A.n(q,B.d,q,p),new A.n(s,B.d,s,r),new A.n(q,B.d,q,p),o,o,n,o,n),new A.ij(),o,o,n,o,n,t.u)},
fF(){var s=this,r=A.A("["),q=s.gfs(),p=t.gy,o=s.gfp(),n=s.gfu(),m=s.gfG(),l=s.gdh(),k=s.gd0(),j=s.gfI()
p=A.bs(A.h([new A.n(q,B.d,q,p),new A.n(o,B.d,o,p),new A.n(n,B.d,n,p),new A.n(m,B.d,m,p),new A.n(l,B.d,l,t.hN),new A.n(k,B.d,k,t.dE),new A.n(j,B.d,j,p),A.aK(B.n,"input expected",!1)],t.C),null,t.oH)
j=t.N
return A.ce(A.aT(r,new A.bS('"]" expected',new A.aw(A.A("]"),0,9007199254740991,p,t.mP)),A.A("]"),j,j,j),new A.il(),j,j,j,j)},
ft(){var s=A.A("<!ELEMENT"),r=this.ga9(),q=this.gaA()
q=A.bs(A.h([new A.n(r,B.d,r,t.h),new A.n(q,B.d,q,t.M),A.aK(B.n,"input expected",!1)],t.Y),null,t.K)
r=t.N
return A.aT(s,new A.aw(A.A(">"),0,9007199254740991,q,t.I),A.A(">"),r,t.f,r)},
fq(){var s=A.A("<!ATTLIST"),r=this.ga9(),q=this.gaA()
q=A.bs(A.h([new A.n(r,B.d,r,t.h),new A.n(q,B.d,q,t.M),A.aK(B.n,"input expected",!1)],t.Y),null,t.K)
r=t.N
return A.aT(s,new A.aw(A.A(">"),0,9007199254740991,q,t.I),A.A(">"),r,t.f,r)},
fv(){var s=A.A("<!ENTITY"),r=this.ga9(),q=this.gaA()
q=A.bs(A.h([new A.n(r,B.d,r,t.h),new A.n(q,B.d,q,t.M),A.aK(B.n,"input expected",!1)],t.Y),null,t.K)
r=t.N
return A.aT(s,new A.aw(A.A(">"),0,9007199254740991,q,t.I),A.A(">"),r,t.f,r)},
fH(){var s=A.A("<!NOTATION"),r=this.ga9(),q=this.gaA()
q=A.bs(A.h([new A.n(r,B.d,r,t.h),new A.n(q,B.d,q,t.M),A.aK(B.n,"input expected",!1)],t.Y),null,t.K)
r=t.N
return A.aT(s,new A.aw(A.A(">"),0,9007199254740991,q,t.I),A.A(">"),r,t.f,r)},
fJ(){var s=this.ga9(),r=t.N
return A.aT(A.A("%"),new A.n(s,B.d,s,t.h),A.A(";"),r,r,r)},
dS(){var s="whitespace expected"
return A.kA(A.aK(B.a6,s,!1),1,9007199254740991,s)},
dT(){var s="whitespace expected"
return A.kA(A.aK(B.a6,s,!1),0,9007199254740991,s)},
h0(){return new A.h_("name expected")}}
A.ig.prototype={
$1(a){var s=null
return new A.bH(A.q(a),this.a.a,s,s,s,s)},
$S:57}
A.ir.prototype={
$5(a,b,c,d,e){var s=null
A.q(a)
A.q(b)
t.E.a(c)
A.q(d)
return new A.L(b,c,A.q(e)==="/>",s,s,s,s,s,s,s)},
$S:58}
A.id.prototype={
$3(a,b,c){var s=null
A.q(a)
A.q(b)
t.R.a(c)
return new A.a1(b,this.a.a.d4(c.a),c.b,s,s,s,s)},
$S:59}
A.i9.prototype={
$4(a,b,c,d){A.q(a)
A.q(b)
A.q(c)
return t.R.a(d)},
$S:60}
A.ia.prototype={
$3(a,b,c){A.q(a)
A.q(b)
A.q(c)
return new A.a_(A.lu(A.dc(b)),B.I)},
$S:13}
A.ic.prototype={
$3(a,b,c){A.q(a)
A.q(b)
A.q(c)
return new A.a_(A.lu(A.dc(b)),B.eV)},
$S:13}
A.ib.prototype={
$1(a){return new A.a_(A.q(a),B.I)},
$S:62}
A.io.prototype={
$4(a,b,c,d){var s=null
A.q(a)
A.q(b)
A.q(c)
A.q(d)
return new A.T(b,s,s,s,s,s,s,s)},
$S:63}
A.ih.prototype={
$3(a,b,c){var s=null
A.q(a)
A.q(b)
A.q(c)
return new A.b7(A.dc(b),s,s,s,s)},
$S:64}
A.ie.prototype={
$3(a,b,c){var s=null
A.q(a)
A.q(b)
A.q(c)
return new A.aH(A.dc(b),s,s,s,s)},
$S:65}
A.ii.prototype={
$4(a,b,c,d){var s=null
A.q(a)
t.E.a(b)
A.q(c)
A.q(d)
return new A.aP(b,s,s,s,s)},
$S:66}
A.ip.prototype={
$2(a,b){A.q(a)
return A.dc(A.q(b))},
$S:67}
A.iq.prototype={
$4(a,b,c,d){var s=null
A.q(a)
A.q(b)
A.q(c)
A.q(d)
return new A.b9(b,c,s,s,s,s)},
$S:68}
A.im.prototype={
$8(a,b,c,d,e,f,g,h){var s=null
A.q(a)
A.q(b)
A.q(c)
t.bV.a(d)
A.q(e)
A.jU(f)
A.q(g)
A.q(h)
return new A.b8(c,d,f,s,s,s,s)},
$S:69}
A.ik.prototype={
$3(a,b,c){A.q(a)
A.q(b)
t.R.a(c)
return new A.ae(null,null,c.a,c.b)},
$S:70}
A.ij.prototype={
$5(a,b,c,d,e){var s
A.q(a)
A.q(b)
s=t.R
s.a(c)
A.q(d)
s.a(e)
return new A.ae(c.a,c.b,e.a,e.b)},
$S:71}
A.il.prototype={
$3(a,b,c){A.q(a)
A.q(b)
A.q(c)
return A.dc(b)},
$S:72}
A.ja.prototype={
$1(a){var s=new A.fX(t.j7.a(a)).gfQ()
return A.pU(new A.n(s,B.d,s,t.bj),t.g)},
$S:73}
A.dn.prototype={$ihY:1}
A.a1.prototype={
gu(a){return A.G(this.a,this.b,this.c,B.b,B.b,B.b,B.b,B.b,B.b,B.b,B.b)},
n(a,b){if(b==null)return!1
return b instanceof A.a1&&b.a===this.a&&b.b===this.b&&b.c===this.c},
gbW(){return this.a}}
A.hf.prototype={}
A.hg.prototype={}
A.eo.prototype={
hk(a){return t.g.a(a).ao(this)}};(function aliases(){var s=J.bW.prototype
s.dX=s.k
s=A.bf.prototype
s.c8=s.k
s=A.l.prototype
s.aw=s.a5
s.aK=s.k
s=A.aV.prototype
s.aJ=s.k
s=A.a7.prototype
s.c9=s.a5})();(function installTearOffs(){var s=hunkHelpers._static_2,r=hunkHelpers._static_1,q=hunkHelpers._instance_1u,p=hunkHelpers.installInstanceTearOff,o=hunkHelpers._instance_0u
s(J,"op","mU",75)
r(A,"oE","oF",7)
q(A.bj.prototype,"ghl","hm",47)
q(A.hd.prototype,"gev","ew",79)
s(A,"pE","nt",0)
s(A,"lC","no",0)
s(A,"lE","nv",0)
s(A,"lD","nu",0)
s(A,"pz","nn",0)
s(A,"pC","nr",0)
s(A,"pF","nw",0)
s(A,"pD","ns",0)
s(A,"pB","nq",0)
s(A,"py","nm",0)
s(A,"pA","np",0)
r(A,"pG","nG",4)
r(A,"pJ","nJ",4)
r(A,"pM","nM",4)
r(A,"pK","nK",14)
r(A,"pL","nL",14)
r(A,"pH","nH",4)
r(A,"pI","nI",4)
var n
q(n=A.h7.prototype,"gar","dO",15)
q(n,"gdP","dQ",28)
q(n,"gaF","dN",29)
r(A,"p9","oV",7)
r(A,"p8","oR",7)
r(A,"p7","od",7)
p(n=A.fT.prototype,"geU",0,1,null,["$4$buffer$start$stop","$1"],["cT","eV"],39,0,0)
p(n,"gfd",0,0,null,["$2$buffer$position","$0"],["d_","fe"],40,0,0)
o(n=A.fX.prototype,"gfQ","fR",42)
o(n,"gfa","fb",43)
o(n,"gdU","dV",44)
o(n,"gcY","f7",45)
o(n,"geX","eY",46)
o(n,"geZ","f_",2)
o(n,"gaA","f0",2)
o(n,"gf1","f2",2)
o(n,"gf5","f6",2)
o(n,"gf3","f4",2)
o(n,"gfM","fN",48)
o(n,"gd0","ff",49)
o(n,"gf8","f9",50)
o(n,"gfi","fj",51)
o(n,"gdh","ha",52)
o(n,"gfn","fo",81)
o(n,"gfw","fz",9)
o(n,"gfC","fD",9)
o(n,"gfA","fB",9)
o(n,"gfE","fF",6)
o(n,"gfs","ft",3)
o(n,"gfp","fq",3)
o(n,"gfu","fv",3)
o(n,"gfG","fH",3)
o(n,"gfI","fJ",3)
o(n,"gaS","dS",6)
o(n,"gaT","dT",6)
o(n,"ga9","h0",6)
q(A.eo.prototype,"ghj","hk",74)
s(A,"pe","pW",8)
s(A,"pf","pX",8)
s(A,"pd","pV",8)
s(A,"pN","oH",1)
s(A,"pQ","oK",1)
s(A,"pR","oL",1)
s(A,"pS","oM",1)
s(A,"pP","oJ",1)
s(A,"pO","oI",1)})();(function inheritance(){var s=hunkHelpers.mixin,r=hunkHelpers.inherit,q=hunkHelpers.inheritMany
r(A.F,null)
q(A.F,[A.jA,J.f9,A.e1,J.dg,A.k,A.dh,A.R,A.c,A.hX,A.aE,A.dE,A.cm,A.e9,A.ds,A.c7,A.O,A.bY,A.i2,A.Z,A.cC,A.co,A.bC,A.i3,A.hM,A.h8,A.bP,A.cM,A.hJ,A.dB,A.dA,A.c8,A.d_,A.er,A.ec,A.ha,A.iN,A.b4,A.h5,A.hb,A.ar,A.h6,A.cp,A.ey,A.cE,A.iv,A.iR,A.iO,A.iz,A.dQ,A.eb,A.iA,A.bT,A.aq,A.cc,A.fA,A.bj,A.f2,A.fe,A.f1,A.ap,A.iJ,A.c1,A.bl,A.b5,A.i_,A.bJ,A.hd,A.H,A.i1,A.fr,A.i0,A.bf,A.fo,A.l,A.aV,A.dR,A.i6,A.i5,A.hz,A.y,A.ay,A.f5,A.f3,A.au,A.bA,A.am,A.ac,A.iw,A.iC,A.dS,A.hE,A.d,A.aZ,A.aF,A.cW,A.bR,A.ej,A.ei,A.cj,A.C,A.d4,A.b6,A.h7,A.hc,A.ef,A.cG,A.eg,A.cX,A.bt,A.cn,A.P,A.az,A.ch,A.eh,A.aM,A.fQ,A.av,A.fh,A.fP,A.ae,A.bZ,A.fY,A.is,A.fU,A.fT,A.it,A.iu,A.ep,A.fZ,A.hn,A.hi,A.fX,A.dn,A.hf,A.eo])
q(J.f9,[J.fb,J.dv,J.dw,J.cK,J.cL,J.cJ,J.bV])
q(J.dw,[J.bW,J.w,A.bX,A.dM])
q(J.bW,[J.fs,J.cl,J.bw])
r(J.fa,A.e1)
r(J.hG,J.w)
q(J.cJ,[J.du,J.fc])
q(A.k,[A.c_,A.t,A.cb,A.bF,A.bD,A.c6,A.ew,A.h1,A.h9,A.aR,A.aO,A.fW])
q(A.c_,[A.c3,A.eP])
r(A.ev,A.c3)
r(A.es,A.eP)
r(A.di,A.es)
q(A.R,[A.dy,A.el,A.fd,A.fM,A.fB,A.h4,A.eT,A.be,A.en,A.fL,A.cg,A.f0])
r(A.cY,A.c)
r(A.aL,A.cY)
q(A.t,[A.X,A.dr,A.W,A.bx])
q(A.X,[A.j,A.b1,A.aG,A.dC])
r(A.dq,A.cb)
r(A.cI,A.bD)
r(A.cH,A.c6)
q(A.Z,[A.aQ,A.cr,A.bo])
q(A.aQ,[A.a_,A.cs,A.eD,A.ct,A.d0,A.d1,A.d2])
q(A.cr,[A.d3,A.eE])
q(A.bo,[A.eF,A.eG,A.eH,A.eI,A.eJ])
q(A.cC,[A.ag,A.c5])
q(A.bC,[A.dm,A.eK])
r(A.cD,A.dm)
r(A.dP,A.el)
q(A.bP,[A.eX,A.eY,A.fG,A.jf,A.jh,A.j7,A.j5,A.j6,A.iK,A.iL,A.j4,A.j1,A.jk,A.jj,A.j_,A.j0,A.jr,A.jo,A.hP,A.hQ,A.hS,A.hT,A.hU,A.hx,A.ix,A.iy,A.iI,A.iH,A.hZ,A.hW,A.hw,A.iV,A.i8,A.ig,A.ir,A.id,A.i9,A.ia,A.ic,A.ib,A.io,A.ih,A.ie,A.ii,A.iq,A.im,A.ik,A.ij,A.il,A.ja])
q(A.fG,[A.fD,A.cA])
r(A.b0,A.cM)
q(A.eY,[A.hI,A.jg,A.hL,A.hy,A.iX,A.iY,A.iT,A.jn,A.ip])
r(A.dx,A.b0)
r(A.cN,A.bX)
q(A.dM,[A.dG,A.cO])
q(A.cO,[A.ez,A.eB])
r(A.eA,A.ez)
r(A.dK,A.eA)
r(A.eC,A.eB)
r(A.dL,A.eC)
q(A.dK,[A.dH,A.dI])
q(A.dL,[A.fi,A.dJ,A.fj,A.fk,A.fl,A.dN,A.dO])
r(A.d5,A.h4)
r(A.bI,A.eK)
r(A.ex,A.bI)
q(A.eX,[A.iQ,A.iP,A.jp,A.iU,A.hA,A.iF,A.iE,A.iG,A.iW])
q(A.cE,[A.eV,A.fO,A.fN])
q(A.be,[A.dX,A.f7])
q(A.iz,[A.et,A.ci,A.c0,A.Y,A.bn,A.fq,A.cP,A.bU,A.dt,A.a5,A.fn,A.ed,A.ee,A.ek,A.aX,A.ck,A.fg,A.eu,A.aW,A.N,A.bG])
r(A.e0,A.bf)
q(A.e0,[A.B,A.u])
q(A.l,[A.n,A.a7,A.c9,A.e2,A.e3,A.e4,A.e5,A.e6,A.f4,A.bQ,A.eW,A.fE,A.fv,A.cZ,A.h_])
q(A.a7,[A.bS,A.dD,A.b2,A.ea,A.cf])
q(A.aV,[A.e8,A.bv,A.ff,A.fm,A.S,A.fu,A.fS])
r(A.dj,A.c9)
q(A.eW,[A.cV,A.em])
r(A.eQ,A.cV)
r(A.eR,A.em)
q(A.cf,[A.dz,A.dV])
r(A.aw,A.dz)
q(A.bA,[A.ab,A.ax,A.a6,A.cB])
q(A.hE,[A.hO,A.hD,A.hH,A.i7,A.hv])
q(A.aZ,[A.bg,A.bi])
q(A.C,[A.h3,A.fJ,A.cU,A.e_,A.cT,A.fw,A.fx,A.dZ,A.fy])
q(A.fJ,[A.af,A.dk,A.dF,A.dT])
q(A.af,[A.bz,A.cQ,A.cF,A.fH,A.f6])
q(A.bz,[A.fR,A.fI,A.fC])
q(A.P,[A.fz,A.h2])
r(A.f_,A.h2)
r(A.fV,A.bZ)
r(A.hl,A.fY)
r(A.h0,A.hl)
r(A.hh,A.hn)
r(A.hj,A.hi)
r(A.hk,A.hj)
r(A.J,A.hk)
q(A.J,[A.aH,A.b7,A.aP,A.b8,A.he,A.b9,A.hm,A.bH])
r(A.T,A.he)
r(A.L,A.hm)
r(A.hg,A.hf)
r(A.a1,A.hg)
s(A.cY,A.bY)
s(A.eP,A.c)
s(A.ez,A.c)
s(A.eA,A.O)
s(A.eB,A.c)
s(A.eC,A.O)
s(A.h2,A.aM)
s(A.hl,A.is)
s(A.hn,A.eo)
s(A.hi,A.fZ)
s(A.hj,A.iu)
s(A.hk,A.it)
s(A.he,A.ep)
s(A.hm,A.ep)
s(A.hf,A.ep)
s(A.hg,A.fZ)})()
var v={G:typeof self!="undefined"?self:globalThis,typeUniverse:{eC:new Map(),tR:{},eT:{},tPV:{},sEA:[]},mangledGlobalNames:{e:"int",v:"double",aB:"num",a:"String",ai:"bool",cc:"Null",m:"List",F:"Object",aN:"Map",M:"JSObject"},mangledNames:{},types:["~(b6,ai)","au(m<v>,au)","l<+(a,N)>()","l<@>()","ac(b6)","ai(a)","l<a>()","a(bh)","u(u,u)","l<ae>()","@()","~(a,a)","a(e)","+(a,N)(a,a,a)","ac?(b6)","af?(a)","e(+(a,b5),+(a,b5))","cc(M)","~(+memory,work(e,e))","S(a)","S(a,a,a)","@(@,a)","S(e)","e(S,S)","e()","v(y,y,y,y,v)","m<az>?(a)","@(@)","ch?(a)","m<ac>(a)","~(C?)","ac(am)","m<aZ>()","m<C>()","af()","ai(aq<a,a>)","d(d)","~(C)","fK()","~(J{buffer:a?,start:e?,stop:e?})","~({buffer:a?,position:e?})","~(u)","l<J>()","l<eq>()","l<L>()","l<m<a1>>()","l<a1>()","~(F?)","l<T>()","l<b7>()","l<aH>()","l<aP>()","l<b9>()","v(v,v)","v(v)","v(y)","~(y)","bH(a)","L(a,a,m<a1>,a,a)","a1(a,a,+(a,N))","+(a,N)(a,a,a,+(a,N))","@(a)","+(a,N)(a)","T(a,a,a,a)","b7(a,a,a)","aH(a,a,a)","aP(a,m<a1>,a,a)","a(a,a)","b9(a,a,a,a)","b8(a,a,a,ae?,a,a?,a,a)","ae(a,a,+(a,N))","ae(a,a,+(a,N),a,+(a,N))","a(a,a,a)","l<J>(bZ)","~(J)","e(@,@)","ai(v)","~(F?,F?)","~()","+paths,work(e,e)(m<bl>)","aN<a?,e>()","l<b8>()"],interceptorsByTag:null,leafTags:null,arrayRti:Symbol("$ti"),rttc:{"2;":(a,b)=>c=>c instanceof A.a_&&a.b(c.a)&&b.b(c.b),"2;column,line":(a,b)=>c=>c instanceof A.cs&&a.b(c.a)&&b.b(c.b),"2;dashed,needs":(a,b)=>c=>c instanceof A.eD&&a.b(c.a)&&b.b(c.b),"2;dashes,parts":(a,b)=>c=>c instanceof A.ct&&a.b(c.a)&&b.b(c.b),"2;local,prefix":(a,b)=>c=>c instanceof A.d0&&a.b(c.a)&&b.b(c.b),"2;memory,work":(a,b)=>c=>c instanceof A.d1&&a.b(c.a)&&b.b(c.b),"2;paths,work":(a,b)=>c=>c instanceof A.d2&&a.b(c.a)&&b.b(c.b),"3;":(a,b,c)=>d=>d instanceof A.d3&&a.b(d.a)&&b.b(d.b)&&c.b(d.c),"3;counted,dashes,drawn":(a,b,c)=>d=>d instanceof A.eE&&a.b(d.a)&&b.b(d.b)&&c.b(d.c),"4;":a=>b=>b instanceof A.eF&&A.hq(a,b.a),"4;a,b,g,r":a=>b=>b instanceof A.eG&&A.hq(a,b.a),"4;a,h,l,s":a=>b=>b instanceof A.eH&&A.hq(a,b.a),"5;":a=>b=>b instanceof A.eI&&A.hq(a,b.a),"8;":a=>b=>b instanceof A.eJ&&A.hq(a,b.a)}}
A.nV(v.typeUniverse,JSON.parse('{"bw":"bW","fs":"bW","cl":"bW","q8":"bX","fb":{"ai":[],"I":[]},"dv":{"I":[]},"dw":{"M":[]},"bW":{"M":[]},"w":{"m":["1"],"t":["1"],"M":[],"k":["1"]},"fa":{"e1":[]},"hG":{"w":["1"],"m":["1"],"t":["1"],"M":[],"k":["1"]},"dg":{"E":["1"]},"cJ":{"v":[],"aB":[],"bu":["aB"]},"du":{"v":[],"e":[],"aB":[],"bu":["aB"],"I":[]},"fc":{"v":[],"aB":[],"bu":["aB"],"I":[]},"bV":{"a":[],"bu":["a"],"hN":[],"I":[]},"c_":{"k":["2"]},"dh":{"E":["2"]},"c3":{"c_":["1","2"],"k":["2"],"k.E":"2"},"ev":{"c3":["1","2"],"c_":["1","2"],"t":["2"],"k":["2"],"k.E":"2"},"es":{"c":["2"],"m":["2"],"c_":["1","2"],"t":["2"],"k":["2"]},"di":{"es":["1","2"],"c":["2"],"m":["2"],"c_":["1","2"],"t":["2"],"k":["2"],"c.E":"2","k.E":"2"},"dy":{"R":[]},"aL":{"c":["e"],"bY":["e"],"m":["e"],"t":["e"],"k":["e"],"c.E":"e","bY.E":"e"},"t":{"k":["1"]},"X":{"t":["1"],"k":["1"]},"j":{"X":["1"],"t":["1"],"k":["1"],"X.E":"1","k.E":"1"},"aE":{"E":["1"]},"cb":{"k":["2"],"k.E":"2"},"dq":{"cb":["1","2"],"t":["2"],"k":["2"],"k.E":"2"},"dE":{"E":["2"]},"b1":{"X":["2"],"t":["2"],"k":["2"],"X.E":"2","k.E":"2"},"bF":{"k":["1"],"k.E":"1"},"cm":{"E":["1"]},"bD":{"k":["1"],"k.E":"1"},"cI":{"bD":["1"],"t":["1"],"k":["1"],"k.E":"1"},"e9":{"E":["1"]},"dr":{"t":["1"],"k":["1"],"k.E":"1"},"ds":{"E":["1"]},"c6":{"k":["+(e,1)"],"k.E":"+(e,1)"},"cH":{"c6":["1"],"t":["+(e,1)"],"k":["+(e,1)"],"k.E":"+(e,1)"},"c7":{"E":["+(e,1)"]},"cY":{"c":["1"],"bY":["1"],"m":["1"],"t":["1"],"k":["1"]},"aG":{"X":["1"],"t":["1"],"k":["1"],"X.E":"1","k.E":"1"},"a_":{"aQ":[],"Z":[]},"cs":{"aQ":[],"Z":[]},"eD":{"aQ":[],"Z":[]},"ct":{"aQ":[],"Z":[]},"d0":{"aQ":[],"Z":[]},"d1":{"aQ":[],"Z":[]},"d2":{"aQ":[],"Z":[]},"d3":{"cr":[],"Z":[]},"eE":{"cr":[],"Z":[]},"eF":{"bo":[],"Z":[]},"eG":{"bo":[],"Z":[]},"eH":{"bo":[],"Z":[]},"eI":{"bo":[],"Z":[]},"eJ":{"bo":[],"Z":[]},"cC":{"aN":["1","2"]},"ag":{"cC":["1","2"],"aN":["1","2"]},"ew":{"k":["1"],"k.E":"1"},"co":{"E":["1"]},"c5":{"cC":["1","2"],"aN":["1","2"]},"dm":{"bC":["1"],"e7":["1"],"t":["1"],"k":["1"]},"cD":{"dm":["1"],"bC":["1"],"e7":["1"],"t":["1"],"k":["1"]},"dP":{"R":[]},"fd":{"R":[]},"fM":{"R":[]},"bP":{"c4":[]},"eX":{"c4":[]},"eY":{"c4":[]},"fG":{"c4":[]},"fD":{"c4":[]},"cA":{"c4":[]},"fB":{"R":[]},"b0":{"cM":["1","2"],"jC":["1","2"],"aN":["1","2"]},"W":{"t":["1"],"k":["1"],"k.E":"1"},"dB":{"E":["1"]},"bx":{"t":["aq<1,2>"],"k":["aq<1,2>"],"k.E":"aq<1,2>"},"dA":{"E":["aq<1,2>"]},"dx":{"b0":["1","2"],"cM":["1","2"],"jC":["1","2"],"aN":["1","2"]},"aQ":{"Z":[]},"cr":{"Z":[]},"bo":{"Z":[]},"c8":{"nb":[],"hN":[]},"d_":{"dY":[],"bh":[]},"h1":{"k":["dY"],"k.E":"dY"},"er":{"E":["dY"]},"ec":{"bh":[]},"h9":{"k":["bh"],"k.E":"bh"},"ha":{"E":["bh"]},"bX":{"M":[],"I":[]},"cN":{"bX":[],"M":[],"I":[]},"dM":{"M":[]},"dG":{"kg":[],"M":[],"I":[]},"cO":{"aD":["1"],"M":[]},"dK":{"c":["v"],"m":["v"],"aD":["v"],"t":["v"],"M":[],"k":["v"],"O":["v"]},"dL":{"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"]},"dH":{"jw":[],"c":["v"],"m":["v"],"aD":["v"],"t":["v"],"M":[],"k":["v"],"O":["v"],"I":[],"c.E":"v","O.E":"v"},"dI":{"jx":[],"c":["v"],"m":["v"],"aD":["v"],"t":["v"],"M":[],"k":["v"],"O":["v"],"I":[],"c.E":"v","O.E":"v"},"fi":{"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"dJ":{"jy":[],"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"fj":{"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"fk":{"jM":[],"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"fl":{"jN":[],"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"dN":{"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"dO":{"fK":[],"c":["e"],"m":["e"],"aD":["e"],"t":["e"],"M":[],"k":["e"],"O":["e"],"I":[],"c.E":"e","O.E":"e"},"h4":{"R":[]},"d5":{"R":[]},"ar":{"E":["1"]},"aR":{"k":["1"],"k.E":"1"},"bI":{"bC":["1"],"jD":["1"],"e7":["1"],"t":["1"],"k":["1"]},"ex":{"bI":["1"],"bC":["1"],"jD":["1"],"e7":["1"],"t":["1"],"k":["1"]},"cp":{"E":["1"]},"c":{"m":["1"],"t":["1"],"k":["1"]},"cM":{"aN":["1","2"]},"dC":{"n8":["1"],"X":["1"],"t":["1"],"k":["1"],"X.E":"1","k.E":"1"},"ey":{"E":["1"]},"bC":{"e7":["1"],"t":["1"],"k":["1"]},"eK":{"bC":["1"],"e7":["1"],"t":["1"],"k":["1"]},"eV":{"cE":["a","m<e>"]},"fO":{"cE":["a","m<e>"]},"fN":{"cE":["m<e>","a"]},"v":{"aB":[],"bu":["aB"]},"e":{"aB":[],"bu":["aB"]},"m":{"t":["1"],"k":["1"]},"aB":{"bu":["aB"]},"dY":{"bh":[]},"a":{"bu":["a"],"hN":[]},"eT":{"R":[]},"el":{"R":[]},"be":{"R":[]},"dX":{"R":[]},"f7":{"R":[]},"en":{"R":[]},"fL":{"R":[]},"cg":{"R":[]},"f0":{"R":[]},"dQ":{"R":[]},"eb":{"R":[]},"aO":{"k":["e"],"k.E":"e"},"fA":{"E":["e"]},"fo":{"bT":[]},"u":{"bf":[]},"e0":{"bf":[]},"B":{"bf":[]},"n":{"hV":["1"],"l":["1"]},"bS":{"a7":["~","a"],"l":["a"],"a7.T":"~"},"dD":{"a7":["1","2"],"l":["2"],"a7.T":"1"},"e8":{"aV":[]},"bv":{"aV":[]},"ff":{"aV":[]},"fm":{"aV":[]},"S":{"aV":[]},"fu":{"aV":[]},"fS":{"aV":[]},"dj":{"c9":["1","1"],"l":["1"],"c9.R":"1"},"a7":{"l":["2"]},"e2":{"l":["+(1,2)"]},"e3":{"l":["+(1,2,3)"]},"e4":{"l":["+(1,2,3,4)"]},"e5":{"l":["+(1,2,3,4,5)"]},"e6":{"l":["+(1,2,3,4,5,6,7,8)"]},"c9":{"l":["2"]},"b2":{"a7":["1","1"],"l":["1"],"a7.T":"1"},"ea":{"a7":["1","1"],"l":["1"],"a7.T":"1"},"f4":{"l":["~"]},"bQ":{"l":["1"]},"eW":{"l":["a"]},"cV":{"l":["a"]},"eQ":{"l":["a"]},"fE":{"l":["a"]},"em":{"l":["a"]},"eR":{"l":["a"]},"fv":{"l":["a"]},"aw":{"dz":["1"],"cf":["1","m<1>"],"a7":["1","m<1>"],"l":["m<1>"],"a7.T":"1"},"dz":{"cf":["1","m<1>"],"a7":["1","m<1>"],"l":["m<1>"]},"dV":{"cf":["1","m<1>"],"a7":["1","m<1>"],"l":["m<1>"],"a7.T":"1"},"cf":{"a7":["1","2"],"l":["2"]},"dR":{"E":["1"]},"am":{"n5":[]},"ab":{"bA":[]},"ax":{"bA":[]},"a6":{"bA":[]},"cB":{"bA":[]},"bg":{"aZ":[]},"bi":{"aZ":[]},"af":{"C":[]},"h3":{"C":[]},"fJ":{"C":[]},"fR":{"bz":[],"af":[],"C":[]},"bz":{"af":[],"C":[]},"fI":{"bz":[],"af":[],"C":[]},"fC":{"bz":[],"af":[],"C":[]},"dk":{"C":[]},"dF":{"C":[]},"cQ":{"af":[],"C":[]},"cF":{"af":[],"C":[]},"fH":{"af":[],"C":[]},"f6":{"af":[],"C":[]},"dT":{"C":[]},"cT":{"C":[]},"fz":{"P":["C","au"]},"cU":{"C":[]},"e_":{"C":[]},"fw":{"C":[]},"fx":{"C":[]},"dZ":{"C":[]},"fy":{"C":[]},"f_":{"aM":["~","~"],"P":["~","~"],"aM.V":"~"},"fV":{"bZ":[]},"h0":{"bT":[]},"cZ":{"l":["a"]},"h_":{"l":["a"]},"hh":{"eo":[],"hY":["m<J>"]},"aH":{"J":[]},"b7":{"J":[]},"aP":{"J":[]},"b8":{"J":[]},"T":{"J":[]},"b9":{"J":[]},"L":{"J":[]},"eq":{"J":[]},"bH":{"eq":[],"J":[]},"fW":{"k":["J"],"k.E":"J"},"dn":{"hY":["1"]},"mQ":{"m":["e"],"t":["e"],"k":["e"]},"fK":{"m":["e"],"t":["e"],"k":["e"]},"nh":{"m":["e"],"t":["e"],"k":["e"]},"mP":{"m":["e"],"t":["e"],"k":["e"]},"jM":{"m":["e"],"t":["e"],"k":["e"]},"jy":{"m":["e"],"t":["e"],"k":["e"]},"jN":{"m":["e"],"t":["e"],"k":["e"]},"jw":{"m":["v"],"t":["v"],"k":["v"]},"jx":{"m":["v"],"t":["v"],"k":["v"]},"hV":{"l":["1"]}}'))
A.nU(v.typeUniverse,JSON.parse('{"cY":1,"eP":2,"cO":1,"eK":1,"e0":1}'))
var u={b:"SVG contains too many nested reference expansions (possible Denial of Service exploit)."}
var t=(function rtii(){var s=A.at
return{O:s("au"),m8:s("af"),G:s("d"),bP:s("bu<@>"),p1:s("ag<a,a>"),lq:s("cD<a>"),nP:s("dn<a>"),a:s("a6"),fB:s("av"),q:s("f3"),X:s("t<@>"),pf:s("bQ<a>"),cC:s("bQ<~>"),fz:s("R"),L:s("u"),lW:s("bT"),b:s("c4"),U:s("aZ"),z:s("f5"),d6:s("q7"),e7:s("k<@>"),W:s("w<d>"),lR:s("w<f1>"),bh:s("w<av>"),cR:s("w<aZ>"),kG:s("w<M>"),km:s("w<m<bl>>"),_:s("w<C>"),J:s("w<F>"),Y:s("w<l<F>>"),fa:s("w<l<S>>"),ge:s("w<l<+(a,N)>>"),ig:s("w<l<a>>"),em:s("w<l<ae>>"),dy:s("w<l<J>>"),C:s("w<l<@>>"),hu:s("w<ac>"),p9:s("w<am>"),v:s("w<bA>"),mg:s("w<y>"),lU:s("w<S>"),bH:s("w<+(a,b5)>"),fW:s("w<+(l<@>,l<@>,l<@>)>"),s:s("w<a>"),Q:s("w<bl>"),p:s("w<az>"),lr:s("w<b5>"),pp:s("w<J>"),my:s("w<a1>"),oi:s("w<L>"),fc:s("w<c1>"),jT:s("w<bJ>"),n:s("w<v>"),dG:s("w<@>"),t:s("w<e>"),dM:s("w<F?>"),T:s("dv"),m:s("M"),dY:s("bw"),dX:s("aD<@>"),I:s("aw<F>"),k:s("aw<a>"),mP:s("aw<@>"),D:s("ab"),iw:s("dC<d4>"),mf:s("m<aZ>"),m0:s("m<m<bl>>"),j4:s("m<C>"),f:s("m<F>"),lf:s("m<ac>(a)"),aI:s("m<S>"),bF:s("m<a>"),F:s("m<bl>"),n7:s("m<b5>"),iF:s("m<J>"),E:s("m<a1>"),H:s("m<v>"),gs:s("m<@>"),c:s("m<e>"),fi:s("m<a?>"),gc:s("aq<a,a>"),e:s("aN<a,a>"),nQ:s("b1<am,ac>"),j:s("ax"),eb:s("cN"),A:s("C"),P:s("cc"),K:s("F"),bQ:s("b2<+(a,N)>"),nw:s("b2<a>"),ik:s("b2<a?>"),in:s("b2<ae?>"),Z:s("aF"),nV:s("dR<J>"),n4:s("l<@>"),V:s("ac"),jd:s("am"),m9:s("bA"),k8:s("ac(am)"),l:s("dS"),d:s("S"),lZ:s("q9"),aK:s("+()"),l7:s("+(a,b5)"),R:s("+(a,N)"),i9:s("+(c0,a)"),fh:s("+paths,work(e,e)"),mD:s("n<m<a1>>"),M:s("n<+(a,N)>"),h:s("n<a>"),eM:s("n<aH>"),dE:s("n<b7>"),cB:s("n<aP>"),i8:s("n<b8>"),gp:s("n<ae>"),gV:s("n<T>"),bj:s("n<J>"),jk:s("n<a1>"),hN:s("n<b9>"),d8:s("n<L>"),br:s("n<eq>"),gy:s("n<@>"),mi:s("n<~>"),lu:s("dY"),ob:s("hV<@>"),mO:s("aO"),ch:s("e2<a,a>"),mj:s("e6<a,a,a,ae?,a,a?,a,a>"),i3:s("hY<a>"),gl:s("qa"),N:s("a"),r:s("a(bh)"),y:s("B<a>"),k2:s("B<~>"),ac:s("ch"),dz:s("az"),x:s("ei"),B:s("ej"),aJ:s("I"),cx:s("cl"),ar:s("P<C,au>"),cF:s("bF<a>"),mz:s("aH"),oI:s("b7"),ee:s("aP"),dH:s("b8"),u:s("ae"),cW:s("T"),j7:s("bZ"),g:s("J"),fw:s("a1"),co:s("b9"),l3:s("L"),hO:s("eq"),cp:s("cn"),im:s("ex<l<@>>"),ii:s("c1"),lA:s("aR<fr>"),mX:s("aR<S>"),pe:s("aR<J>"),k4:s("ai"),gS:s("ai(a)"),i:s("v"),oH:s("@"),S:s("e"),ix:s("af?(a)"),gK:s("kk<cc>?"),hp:s("aZ?"),mU:s("M?"),e1:s("C?"),iD:s("F?"),w:s("a?"),jt:s("a(bh)?"),bV:s("ae?"),nF:s("h6?"),oy:s("d4?"),fU:s("ai?"),jX:s("v?"),aV:s("e?"),jh:s("aB?"),cZ:s("aB"),o:s("~"),dU:s("~(C)")}})();(function constants(){var s=hunkHelpers.makeConstList
B.dr=J.f9.prototype
B.a=J.w.prototype
B.e=J.du.prototype
B.f=J.cJ.prototype
B.c=J.bV.prototype
B.ds=J.bw.prototype
B.dt=J.dw.prototype
B.ao=A.dG.prototype
B.ap=A.dH.prototype
B.F=A.dI.prototype
B.dM=A.dJ.prototype
B.l=A.dO.prototype
B.ar=J.fs.prototype
B.a2=J.cl.prototype
B.h=new A.au(1,0,0,1,0,0,1)
B.w=new A.a5(3,"srcOver")
B.a3=new A.eV()
B.fc=new A.f2(A.at("f2<0&>"))
B.aT=new A.ds(A.at("ds<0&>"))
B.a4=function getTagFallback(o) {
  var s = Object.prototype.toString.call(o);
  return s.substring(8, s.length - 1);
}
B.aU=function() {
  var toStringFunction = Object.prototype.toString;
  function getTag(o) {
    var s = toStringFunction.call(o);
    return s.substring(8, s.length - 1);
  }
  function getUnknownTag(object, tag) {
    if (/^HTML[A-Z].*Element$/.test(tag)) {
      var name = toStringFunction.call(object);
      if (name == "[object Object]") return null;
      return "HTMLElement";
    }
  }
  function getUnknownTagGenericBrowser(object, tag) {
    if (object instanceof HTMLElement) return "HTMLElement";
    return getUnknownTag(object, tag);
  }
  function prototypeForTag(tag) {
    if (typeof window == "undefined") return null;
    if (typeof window[tag] == "undefined") return null;
    var constructor = window[tag];
    if (typeof constructor != "function") return null;
    return constructor.prototype;
  }
  function discriminator(tag) { return null; }
  var isBrowser = typeof HTMLElement == "function";
  return {
    getTag: getTag,
    getUnknownTag: isBrowser ? getUnknownTagGenericBrowser : getUnknownTag,
    prototypeForTag: prototypeForTag,
    discriminator: discriminator };
}
B.aZ=function(getTagFallback) {
  return function(hooks) {
    if (typeof navigator != "object") return hooks;
    var userAgent = navigator.userAgent;
    if (typeof userAgent != "string") return hooks;
    if (userAgent.indexOf("DumpRenderTree") >= 0) return hooks;
    if (userAgent.indexOf("Chrome") >= 0) {
      function confirm(p) {
        return typeof window == "object" && window[p] && window[p].name == p;
      }
      if (confirm("Window") && confirm("HTMLElement")) return hooks;
    }
    hooks.getTag = getTagFallback;
  };
}
B.aV=function(hooks) {
  if (typeof dartExperimentalFixupGetTag != "function") return hooks;
  hooks.getTag = dartExperimentalFixupGetTag(hooks.getTag);
}
B.aY=function(hooks) {
  if (typeof navigator != "object") return hooks;
  var userAgent = navigator.userAgent;
  if (typeof userAgent != "string") return hooks;
  if (userAgent.indexOf("Firefox") == -1) return hooks;
  var getTag = hooks.getTag;
  var quickMap = {
    "BeforeUnloadEvent": "Event",
    "DataTransfer": "Clipboard",
    "GeoGeolocation": "Geolocation",
    "Location": "!Location",
    "WorkerMessageEvent": "MessageEvent",
    "XMLDocument": "!Document"};
  function getTagFirefox(o) {
    var tag = getTag(o);
    return quickMap[tag] || tag;
  }
  hooks.getTag = getTagFirefox;
}
B.aX=function(hooks) {
  if (typeof navigator != "object") return hooks;
  var userAgent = navigator.userAgent;
  if (typeof userAgent != "string") return hooks;
  if (userAgent.indexOf("Trident/") == -1) return hooks;
  var getTag = hooks.getTag;
  var quickMap = {
    "BeforeUnloadEvent": "Event",
    "DataTransfer": "Clipboard",
    "HTMLDDElement": "HTMLElement",
    "HTMLDTElement": "HTMLElement",
    "HTMLPhraseElement": "HTMLElement",
    "Position": "Geoposition"
  };
  function getTagIE(o) {
    var tag = getTag(o);
    var newTag = quickMap[tag];
    if (newTag) return newTag;
    if (tag == "Object") {
      if (window.DataView && (o instanceof window.DataView)) return "DataView";
    }
    return tag;
  }
  function prototypeForTagIE(tag) {
    var constructor = window[tag];
    if (constructor == null) return null;
    return constructor.prototype;
  }
  hooks.getTag = getTagIE;
  hooks.prototypeForTag = prototypeForTagIE;
}
B.aW=function(hooks) {
  var getTag = hooks.getTag;
  var prototypeForTag = hooks.prototypeForTag;
  function getTagFixed(o) {
    var tag = getTag(o);
    if (tag == "Document") {
      if (!!o.xmlVersion) return "!Document";
      return "!HTMLDocument";
    }
    return tag;
  }
  function prototypeForTagFixed(tag) {
    if (tag == "Document") return null;
    return prototypeForTag(tag);
  }
  hooks.getTag = getTagFixed;
  hooks.prototypeForTag = prototypeForTagFixed;
}
B.a5=function(hooks) { return hooks; }

B.B=new A.fe(A.at("fe<a1>"))
B.b_=new A.dQ()
B.b=new A.hX()
B.L=new A.fO()
B.C=new A.i6()
B.a6=new A.fS()
B.dQ={amp:0,apos:1,gt:2,lt:3,quot:4}
B.dF=new A.ag(B.dQ,["&","'",">","<",'"'],t.p1)
B.a7=new A.fV()
B.u=new A.h3()
B.dY=new A.cP(3,"close")
B.D=new A.cB(B.dY)
B.M=new A.d(4294967295)
B.b0=new A.bt(!1,B.M)
B.b1=new A.bt(!1,null)
B.E=new A.bt(!0,null)
B.p=new A.d(4278190080)
B.d4=new A.bv(!1)
B.n=new A.bv(!0)
B.ah=new A.aW(0,"path")
B.d5=new A.aW(2,"saveLayer")
B.d7=new A.aW(4,"clip")
B.d9=new A.aW(6,"text")
B.da=new A.aW(7,"image")
B.db=new A.aW(8,"pattern")
B.dc=new A.aW(9,"textPosition")
B.d8=new A.aW(5,"mask")
B.dd=new A.av(null,B.d8,null,null,null,null)
B.d6=new A.aW(3,"restore")
B.x=new A.av(null,B.d6,null,null,null,null)
B.N=new A.bR(B.p,null)
B.de=new A.aX(0,"w100")
B.df=new A.aX(1,"w200")
B.dg=new A.aX(2,"w300")
B.O=new A.aX(3,"w400")
B.dh=new A.aX(4,"w500")
B.di=new A.aX(5,"w600")
B.ai=new A.aX(6,"w700")
B.dj=new A.aX(7,"w800")
B.dk=new A.aX(8,"w900")
B.P=new A.dt(0,"objectBoundingBox")
B.dl=new A.dt(1,"userSpaceOnUse")
B.aj=new A.dt(2,"transformed")
B.du=s([192,193,194],t.t)
B.eh=new A.az(!1,0,0,0,0)
B.dv=s([B.eh],t.p)
B.dz=s([],t.km)
B.dy=s([],t.C)
B.dw=s([],t.v)
B.y=s([],t.s)
B.dA=s([],t.Q)
B.dx=s([],t.n)
B.d=s([],t.dM)
B.ei=new A.az(!0,0,0,0,0)
B.dB=s([B.ei],t.p)
B.dC=s(["rem","em","ex","px","pt","%"],t.s)
B.R=new A.Y(1,"close")
B.W=new A.Y(2,"moveToAbs")
B.X=new A.Y(3,"moveToRel")
B.au=new A.Y(4,"lineToAbs")
B.av=new A.Y(5,"lineToRel")
B.Y=new A.Y(6,"cubicToAbs")
B.Z=new A.Y(7,"cubicToRel")
B.a_=new A.Y(8,"quadToAbs")
B.a0=new A.Y(9,"quadToRel")
B.es=new A.Y(10,"arcToAbs")
B.et=new A.Y(11,"arcToRel")
B.eu=new A.Y(12,"lineToHorizontalAbs")
B.ev=new A.Y(13,"lineToHorizontalRel")
B.ew=new A.Y(14,"lineToVerticalAbs")
B.ex=new A.Y(15,"lineToVerticalRel")
B.S=new A.Y(16,"smoothCubicToAbs")
B.T=new A.Y(17,"smoothCubicToRel")
B.U=new A.Y(18,"smoothQuadToAbs")
B.V=new A.Y(19,"smoothQuadToRel")
B.dD=new A.c5([90,B.R,122,B.R,77,B.W,109,B.X,76,B.au,108,B.av,67,B.Y,99,B.Z,81,B.a_,113,B.a0,65,B.es,97,B.et,72,B.eu,104,B.ev,86,B.ew,118,B.ex,83,B.S,115,B.T,84,B.U,116,B.V],A.at("c5<e,Y>"))
B.dT={circle:0,path:1,rect:2,polygon:3,polyline:4,ellipse:5,line:6}
B.al=new A.ag(B.dT,[A.pG(),A.pJ(),A.pM(),A.pK(),A.pL(),A.pH(),A.pI()],A.at("ag<a,ac?(b6)>"))
B.dR={svg:0,g:1,a:2,use:3,symbol:4,mask:5,pattern:6,radialGradient:7,linearGradient:8,clipPath:9,image:10,text:11,tspan:12,filter:13}
B.dE=new A.ag(B.dR,[A.pE(),A.lC(),A.lC(),A.pF(),A.lD(),A.lD(),A.pC(),A.pD(),A.pB(),A.py(),A.pA(),A.lE(),A.lE(),A.pz()],A.at("ag<a,~(b6,ai)>"))
B.dG=new A.c5([8,"\\b",9,"\\t",10,"\\n",11,"\\v",12,"\\f",13,"\\r",34,'\\"',39,"\\'",92,"\\\\"],A.at("c5<e,a>"))
B.dU={aliceblue:0,antiquewhite:1,aqua:2,aquamarine:3,azure:4,beige:5,bisque:6,black:7,blanchedalmond:8,blue:9,blueviolet:10,brown:11,burlywood:12,cadetblue:13,chartreuse:14,chocolate:15,coral:16,cornflowerblue:17,cornsilk:18,crimson:19,cyan:20,darkblue:21,darkcyan:22,darkgoldenrod:23,darkgray:24,darkgreen:25,darkgrey:26,darkkhaki:27,darkmagenta:28,darkolivegreen:29,darkorange:30,darkorchid:31,darkred:32,darksalmon:33,darkseagreen:34,darkslateblue:35,darkslategray:36,darkslategrey:37,darkturquoise:38,darkviolet:39,deeppink:40,deepskyblue:41,dimgray:42,dimgrey:43,dodgerblue:44,firebrick:45,floralwhite:46,forestgreen:47,fuchsia:48,gainsboro:49,ghostwhite:50,gold:51,goldenrod:52,gray:53,grey:54,green:55,greenyellow:56,honeydew:57,hotpink:58,indianred:59,indigo:60,ivory:61,khaki:62,lavender:63,lavenderblush:64,lawngreen:65,lemonchiffon:66,lightblue:67,lightcoral:68,lightcyan:69,lightgoldenrodyellow:70,lightgray:71,lightgreen:72,lightgrey:73,lightpink:74,lightsalmon:75,lightseagreen:76,lightskyblue:77,lightslategray:78,lightslategrey:79,lightsteelblue:80,lightyellow:81,lime:82,limegreen:83,linen:84,magenta:85,maroon:86,mediumaquamarine:87,mediumblue:88,mediumorchid:89,mediumpurple:90,mediumseagreen:91,mediumslateblue:92,mediumspringgreen:93,mediumturquoise:94,mediumvioletred:95,midnightblue:96,mintcream:97,mistyrose:98,moccasin:99,navajowhite:100,navy:101,oldlace:102,olive:103,olivedrab:104,orange:105,orangered:106,orchid:107,palegoldenrod:108,palegreen:109,paleturquoise:110,palevioletred:111,papayawhip:112,peachpuff:113,peru:114,pink:115,plum:116,powderblue:117,purple:118,red:119,rosybrown:120,royalblue:121,saddlebrown:122,salmon:123,sandybrown:124,seagreen:125,seashell:126,sienna:127,silver:128,skyblue:129,slateblue:130,slategray:131,slategrey:132,snow:133,springgreen:134,steelblue:135,tan:136,teal:137,thistle:138,tomato:139,transparent:140,turquoise:141,violet:142,wheat:143,white:144,whitesmoke:145,yellow:146,yellowgreen:147}
B.cp=new A.d(4293982463)
B.cz=new A.d(4294634455)
B.a8=new A.d(4278255615)
B.bC=new A.d(4286578644)
B.cr=new A.d(4293984255)
B.cu=new A.d(4294309340)
B.cS=new A.d(4294960324)
B.cU=new A.d(4294962125)
B.b6=new A.d(4278190335)
B.bI=new A.d(4287245282)
B.bU=new A.d(4289014314)
B.ch=new A.d(4292786311)
B.bu=new A.d(4284456608)
B.bB=new A.d(4286578432)
B.c8=new A.d(4291979550)
B.cI=new A.d(4294934352)
B.bv=new A.d(4284782061)
B.cY=new A.d(4294965468)
B.ce=new A.d(4292613180)
B.b4=new A.d(4278190219)
B.ba=new A.d(4278225803)
B.c0=new A.d(4290283019)
B.ae=new A.d(4289309097)
B.b7=new A.d(4278215680)
B.c3=new A.d(4290623339)
B.bK=new A.d(4287299723)
B.bt=new A.d(4283788079)
B.cJ=new A.d(4294937600)
B.bR=new A.d(4288230092)
B.bJ=new A.d(4287299584)
B.ck=new A.d(4293498490)
B.bM=new A.d(4287609999)
B.bq=new A.d(4282924427)
B.a9=new A.d(4281290575)
B.bc=new A.d(4278243025)
B.bP=new A.d(4287889619)
B.cE=new A.d(4294907027)
B.bb=new A.d(4278239231)
B.aa=new A.d(4285098345)
B.bh=new A.d(4280193279)
B.c_=new A.d(4289864226)
B.d_=new A.d(4294966e3)
B.bj=new A.d(4280453922)
B.ag=new A.d(4294902015)
B.cf=new A.d(4292664540)
B.cx=new A.d(4294506751)
B.cO=new A.d(4294956800)
B.cc=new A.d(4292519200)
B.ad=new A.d(4286611584)
B.b8=new A.d(4278222848)
B.bW=new A.d(4289593135)
B.cq=new A.d(4293984240)
B.cH=new A.d(4294928820)
B.c6=new A.d(4291648604)
B.bs=new A.d(4283105410)
B.d3=new A.d(4294967280)
B.co=new A.d(4293977740)
B.cj=new A.d(4293322490)
B.cW=new A.d(4294963445)
B.bA=new A.d(4286381056)
B.cZ=new A.d(4294965965)
B.bV=new A.d(4289583334)
B.cn=new A.d(4293951616)
B.ci=new A.d(4292935679)
B.cB=new A.d(4294638290)
B.af=new A.d(4292072403)
B.bN=new A.d(4287688336)
B.cM=new A.d(4294948545)
B.cK=new A.d(4294942842)
B.bi=new A.d(4280332970)
B.bH=new A.d(4287090426)
B.ac=new A.d(4286023833)
B.bY=new A.d(4289774814)
B.d2=new A.d(4294967264)
B.be=new A.d(4278255360)
B.bl=new A.d(4281519410)
B.cA=new A.d(4294635750)
B.bD=new A.d(4286578688)
B.bw=new A.d(4284927402)
B.b5=new A.d(4278190285)
B.c1=new A.d(4290401747)
B.bO=new A.d(4287852763)
B.bm=new A.d(4282168177)
B.bz=new A.d(4286277870)
B.bd=new A.d(4278254234)
B.br=new A.d(4282962380)
B.c5=new A.d(4291237253)
B.bg=new A.d(4279834992)
B.cw=new A.d(4294311930)
B.cT=new A.d(4294960353)
B.cR=new A.d(4294960309)
B.cQ=new A.d(4294958765)
B.b3=new A.d(4278190208)
B.cC=new A.d(4294833638)
B.bF=new A.d(4286611456)
B.by=new A.d(4285238819)
B.cL=new A.d(4294944e3)
B.cF=new A.d(4294919424)
B.cb=new A.d(4292505814)
B.cm=new A.d(4293847210)
B.bQ=new A.d(4288215960)
B.bX=new A.d(4289720046)
B.cd=new A.d(4292571283)
B.cV=new A.d(4294963157)
B.cP=new A.d(4294957753)
B.c7=new A.d(4291659071)
B.cN=new A.d(4294951115)
B.cg=new A.d(4292714717)
B.bZ=new A.d(4289781990)
B.bE=new A.d(4286578816)
B.cD=new A.d(4294901760)
B.c2=new A.d(4290547599)
B.bo=new A.d(4282477025)
B.bL=new A.d(4287317267)
B.cy=new A.d(4294606962)
B.cs=new A.d(4294222944)
B.bk=new A.d(4281240407)
B.cX=new A.d(4294964718)
B.bT=new A.d(4288696877)
B.c4=new A.d(4290822336)
B.bG=new A.d(4287090411)
B.bx=new A.d(4285160141)
B.ab=new A.d(4285563024)
B.d0=new A.d(4294966010)
B.bf=new A.d(4278255487)
B.bp=new A.d(4282811060)
B.c9=new A.d(4291998860)
B.b9=new A.d(4278222976)
B.ca=new A.d(4292394968)
B.cG=new A.d(4294927175)
B.b2=new A.d(16777215)
B.bn=new A.d(4282441936)
B.cl=new A.d(4293821166)
B.ct=new A.d(4294303411)
B.cv=new A.d(4294309365)
B.d1=new A.d(4294967040)
B.bS=new A.d(4288335154)
B.dH=new A.ag(B.dU,[B.cp,B.cz,B.a8,B.bC,B.cr,B.cu,B.cS,B.p,B.cU,B.b6,B.bI,B.bU,B.ch,B.bu,B.bB,B.c8,B.cI,B.bv,B.cY,B.ce,B.a8,B.b4,B.ba,B.c0,B.ae,B.b7,B.ae,B.c3,B.bK,B.bt,B.cJ,B.bR,B.bJ,B.ck,B.bM,B.bq,B.a9,B.a9,B.bc,B.bP,B.cE,B.bb,B.aa,B.aa,B.bh,B.c_,B.d_,B.bj,B.ag,B.cf,B.cx,B.cO,B.cc,B.ad,B.ad,B.b8,B.bW,B.cq,B.cH,B.c6,B.bs,B.d3,B.co,B.cj,B.cW,B.bA,B.cZ,B.bV,B.cn,B.ci,B.cB,B.af,B.bN,B.af,B.cM,B.cK,B.bi,B.bH,B.ac,B.ac,B.bY,B.d2,B.be,B.bl,B.cA,B.ag,B.bD,B.bw,B.b5,B.c1,B.bO,B.bm,B.bz,B.bd,B.br,B.c5,B.bg,B.cw,B.cT,B.cR,B.cQ,B.b3,B.cC,B.bF,B.by,B.cL,B.cF,B.cb,B.cm,B.bQ,B.bX,B.cd,B.cV,B.cP,B.c7,B.cN,B.cg,B.bZ,B.bE,B.cD,B.c2,B.bo,B.bL,B.cy,B.cs,B.bk,B.cX,B.bT,B.c4,B.bG,B.bx,B.ab,B.ab,B.d0,B.bf,B.bp,B.c9,B.b9,B.ca,B.cG,B.b2,B.bn,B.cl,B.ct,B.M,B.cv,B.d1,B.bS],A.at("ag<a,d>"))
B.dS={}
B.am=new A.ag(B.dS,[],t.p1)
B.dO={multiply:0,screen:1,overlay:2,darken:3,lighten:4,"color-dodge":5,"color-burn":6,"hard-light":7,"soft-light":8,difference:9,exclusion:10,hue:11,saturation:12,color:13,luminosity:14}
B.aN=new A.a5(24,"multiply")
B.aD=new A.a5(14,"screen")
B.aE=new A.a5(15,"overlay")
B.aF=new A.a5(16,"darken")
B.aG=new A.a5(17,"lighten")
B.aH=new A.a5(18,"colorDodge")
B.aI=new A.a5(19,"colorBurn")
B.aJ=new A.a5(20,"hardLight")
B.aK=new A.a5(21,"softLight")
B.aL=new A.a5(22,"difference")
B.aM=new A.a5(23,"exclusion")
B.aO=new A.a5(25,"hue")
B.aP=new A.a5(26,"saturation")
B.aQ=new A.a5(27,"color")
B.aR=new A.a5(28,"luminosity")
B.dI=new A.ag(B.dO,[B.aN,B.aD,B.aE,B.aF,B.aG,B.aH,B.aI,B.aJ,B.aK,B.aL,B.aM,B.aO,B.aP,B.aQ,B.aR],A.at("ag<a,a5>"))
B.aq={png:0,jpeg:1,jpg:2,webp:3,gif:4,bmp:5}
B.dm=new A.bU(0,"png")
B.ak=new A.bU(1,"jpeg")
B.dn=new A.bU(2,"webp")
B.dp=new A.bU(3,"gif")
B.dq=new A.bU(4,"bmp")
B.dJ=new A.ag(B.aq,[B.dm,B.ak,B.ak,B.dn,B.dp,B.dq],A.at("ag<a,bU>"))
B.dP={matrix:0,translate:1,scale:2,rotate:3,skewX:4,skewY:5}
B.dK=new A.ag(B.dP,[A.pN(),A.pS(),A.pP(),A.pO(),A.pQ(),A.pR()],A.at("ag<a,au(m<v>,au)>"))
B.an=new A.fg(0,"alpha")
B.dL=new A.fg(1,"luminance")
B.aS=new A.a5(6,"dstIn")
B.dV=new A.aF(B.aS,null,B.N,null,null)
B.dW=new A.fn(0,"fill")
B.dX=new A.fn(1,"stroke")
B.q=new A.cP(0,"move")
B.j=new A.cP(1,"line")
B.i=new A.cP(2,"cubic")
B.m=new A.fq(0,"nonZero")
B.dZ=new A.fq(1,"evenOdd")
B.G=new A.y(0,0)
B.e_=new A.a_(0,0)
B.e0=new A.a_(1,1)
B.e1=new A.a_(2,1)
B.e2=new A.a_(4,1)
B.e3=new A.a_(5,4)
B.e4=new A.a_(6,1)
B.fd=new A.cs(1,1)
B.e5=new A.ct(1/0,0)
B.I=new A.N('"',1,"DOUBLE_QUOTE")
B.e6=new A.a_("",B.I)
B.e7=new A.ay(0,0,0,0)
B.e8=new A.ay(-1e9,-1e9,1e9,1e9)
B.e9=new A.cD(B.aq,6,t.lq)
B.dN={"writing-mode":0,"glyph-orientation-vertical":1,"glyph-orientation-horizontal":2,direction:3,"text-anchor":4,"font-family":5,"font-style":6,"font-variant":7,"font-weight":8,"font-stretch":9,"font-size":10,"font-size-adjust":11,font:12,kerning:13,"letter-spacing":14,"word-spacing":15,fill:16,"fill-rule":17,"fill-opacity":18,stroke:19,"stroke-width":20,"stroke-linecap":21,"stroke-linejoin":22,"stroke-miterlimit":23,"stroke-dasharray":24,"stroke-dashoffset":25,"stroke-opacity":26,visibility:27,"marker-start":28,marker:29,"color-interpolation":30,"color-interpolation-filters":31,"color-rendering":32,"shape-rendering":33,"text-rendering":34,"image-rendering":35,color:36,"color-profile":37,"clip-rule":38,"pointer-events":39,cursor:40}
B.ea=new A.cD(B.dN,41,t.lq)
B.eb=new A.ed(0,"butt")
B.ec=new A.ed(1,"round")
B.ed=new A.ed(2,"square")
B.ee=new A.ee(0,"miter")
B.ef=new A.ee(1,"round")
B.eg=new A.ee(2,"bevel")
B.k=new A.ef(B.am,null,null,B.b1,null,null,B.h,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null)
B.ej=new A.ap("The SVG has more than one DOCTYPE with declarations")
B.ek=new A.ap("The declarations in the DOCTYPE of the SVG do not end")
B.el=new A.ap("The SVG has a gradient with more than 65535 color stops. Convert it to PNG or WebP, or simplify it")
B.em=new A.ap("The SVG has a transform with a number of more than 1000 characters")
B.en=new A.ap("The SVG has a transform that is not a list of functions")
B.eo=new A.ap("The SVG has too many dashes. Convert it to PNG or WebP, or simplify it")
B.ep=new A.ap("The SVG has a negative value in a stroke-dasharray")
B.eq=new A.ap("The SVG has a filter with more than 16 layers. Convert it to PNG or WebP, or simplify it")
B.er=new A.ap("The SVG has a color of more than 200 characters")
B.r=new A.ap("The SVG has too many elements, or draws them too many times. Convert it to PNG or WebP, or simplify it")
B.Q=new A.ci(0,"group")
B.z=new A.ci(1,"use")
B.H=new A.ci(2,"shape")
B.as=new A.ci(3,"image")
B.at=new A.ci(4,"words")
B.t=new A.Y(0,"unknown")
B.fe=new A.eh(B.p,14,7)
B.aw=new A.ck(0,"solid")
B.ey=new A.ck(1,"double")
B.ez=new A.ck(2,"dotted")
B.eA=new A.ck(3,"dashed")
B.eB=new A.ck(4,"wavy")
B.ax=new A.cj(0)
B.eC=new A.cj(1)
B.eD=new A.cj(2)
B.eE=new A.cj(4)
B.a1=new A.ek(0,"clamp")
B.eF=new A.ek(1,"repeated")
B.eG=new A.ek(2,"mirror")
B.eH=A.aU("q4")
B.eI=A.aU("kg")
B.eJ=A.aU("jw")
B.eK=A.aU("jx")
B.eL=A.aU("mP")
B.eM=A.aU("jy")
B.eN=A.aU("mQ")
B.eO=A.aU("M")
B.eP=A.aU("F")
B.eQ=A.aU("jM")
B.eR=A.aU("jN")
B.eS=A.aU("nh")
B.eT=A.aU("fK")
B.eU=new A.fN(!0)
B.eV=new A.N("'",0,"SINGLE_QUOTE")
B.eW=new A.bG(1,"CDATA")
B.eX=new A.bG(11,"PROCESSING")
B.eY=new A.bG(12,"TEXT")
B.eZ=new A.bG(2,"COMMENT")
B.f_=new A.bG(3,"DECLARATION")
B.f0=new A.bG(4,"DOCUMENT_TYPE")
B.ay=new A.bG(7,"ELEMENT")
B.A=new A.et(0,"none")
B.az=new A.et(1,"started")
B.f1=new A.et(2,"done")
B.f2=new A.bn(0,"size")
B.aA=new A.bn(1,"images")
B.aB=new A.bn(2,"shaders")
B.J=new A.bn(3,"paints")
B.f3=new A.bn(4,"paths")
B.f4=new A.bn(5,"textPositions")
B.f5=new A.bn(6,"text")
B.o=new A.bn(7,"commands")
B.f6=new A.eu(0,"pixels")
B.f7=new A.eu(1,"percentage")
B.f8=new A.eu(2,"em")
B.aC=new A.c0(0,"pattern")
B.f9=new A.c0(1,"mask")
B.fa=new A.c0(2,"clip")
B.K=new A.c0(3,"content")
B.fb=new A.c0(4,"leave")
B.v=new A.H(0,0)})();(function staticFields(){$.iB=null
$.aI=A.h([],t.J)
$.kw=null
$.ke=null
$.kd=null
$.lp=null
$.lj=null
$.lJ=null
$.j9=null
$.ji=null
$.k1=null
$.iD=A.h([],A.at("w<m<F>?>"))
$.ng=A.n_(["xx-small",10,"x-small",12,"small",14,"medium",18,"large",22,"x-large",26,"xx-large",32],t.N,t.i)})();(function lazyInitializers(){var s=hunkHelpers.lazyFinal
s($,"q6","lR",()=>A.jc("_$dart_dartClosure"))
s($,"q5","k5",()=>A.jc("_$dart_dartClosure_dartJSInterop"))
s($,"qI","mj",()=>A.h([new J.fa()],A.at("w<e1>")))
s($,"qd","lU",()=>A.bE(A.i4({
toString:function(){return"$receiver$"}})))
s($,"qe","lV",()=>A.bE(A.i4({$method$:null,
toString:function(){return"$receiver$"}})))
s($,"qf","lW",()=>A.bE(A.i4(null)))
s($,"qg","lX",()=>A.bE(function(){var $argumentsExpr$="$arguments$"
try{null.$method$($argumentsExpr$)}catch(r){return r.message}}()))
s($,"qj","m_",()=>A.bE(A.i4(void 0)))
s($,"qk","m0",()=>A.bE(function(){var $argumentsExpr$="$arguments$"
try{(void 0).$method$($argumentsExpr$)}catch(r){return r.message}}()))
s($,"qi","lZ",()=>A.bE(A.kH(null)))
s($,"qh","lY",()=>A.bE(function(){try{null.$method$}catch(r){return r.message}}()))
s($,"qm","m2",()=>A.bE(A.kH(void 0)))
s($,"ql","m1",()=>A.bE(function(){try{(void 0).$method$}catch(r){return r.message}}()))
s($,"qs","m7",()=>A.jF(4096))
s($,"qq","m5",()=>new A.iQ().$0())
s($,"qr","m6",()=>new A.iP().$0())
s($,"qp","m4",()=>new Int8Array(A.bL(A.h([-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-1,-2,-2,-2,-2,-2,62,-2,62,-2,63,52,53,54,55,56,57,58,59,60,61,-2,-2,-2,-1,-2,-2,-2,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,-2,-2,-2,-2,63,-2,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,-2,-2,-2,-2,-2],t.t))))
s($,"qo","m3",()=>A.jF(0))
s($,"qz","bc",()=>A.jm(B.eP))
s($,"qP","mq",()=>A.ao("\\s",!0))
s($,"qw","ma",()=>A.ao("[ ,]",!0))
s($,"qO","mp",()=>A.ao("[ ,]+",!0))
s($,"qx","mb",()=>A.ao("[\\s,]",!0))
s($,"qG","mh",()=>A.l3(!1))
s($,"qH","mi",()=>A.l3(!0))
s($,"qn","cz",()=>A.jF(8))
s($,"qB","me",()=>B.c.bl("(?<commaRed>%DIGIT%)\\s*,\\s*(?<commaGreen>%DIGIT%)\\s*,\\s*(?<commaBlue>%DIGIT%)(?:\\s*,\\s*(?<commaAlpha>%DIGIT%))?","%DIGIT%","(-?(?:\\d*\\.?\\d+|\\d+\\.)%?)"))
s($,"qD","mg",()=>B.c.bl("(?<spaceRed>%DIGIT%)\\s+(?<spaceGreen>%DIGIT%)\\s+(?<spaceBlue>%DIGIT%)(?:\\s*\\/\\s*(?<spaceAlpha>%DIGIT%))?","%DIGIT%","(-?(?:\\d*\\.?\\d+|\\d+\\.)%?)"))
s($,"qv","m9",()=>A.ao("rgba?\\(\\s*(?:"+$.me()+"|"+$.mg()+")\\s*\\)",!1))
s($,"qA","md",()=>B.c.bl("(?<commaHue>%DIGIT%)\\s*,\\s*(?<commaSaturation>%DIGIT%)\\s*,\\s*(?<commaLightness>%DIGIT%)(?:\\s*,\\s*(?<commaHslAlpha>%DIGIT%))?","%DIGIT%","(-?(?:\\d*\\.?\\d+|\\d+\\.)%?)"))
s($,"qC","mf",()=>B.c.bl("(?<spaceHue>%DIGIT%)\\s+(?<spaceSaturation>%DIGIT%)\\s+(?<spaceLightness>%DIGIT%)(?:\\s*\\/\\s*(?<spaceHslAlpha>%DIGIT%))?","%DIGIT%","(-?(?:\\d*\\.?\\d+|\\d+\\.)%?)"))
s($,"qu","m8",()=>A.ao("hsla?\\(\\s*(?:"+$.md()+"|"+$.mf()+")\\s*\\)",!1))
s($,"qQ","jt",()=>A.ao("\\s",!0))
s($,"qK","ml",()=>A.ao("[\\s,]+",!0))
s($,"qb","lS",()=>A.ao(" +",!0))
s($,"qc","lT",()=>A.ao("[\\s,]",!0))
s($,"qN","mo",()=>A.ao("^( *,?([^(]+)\\(([^)]*)\\))*$",!0))
s($,"qM","mn",()=>A.ao(" *,?([^(]+)\\(([^)]*)\\)",!0))
s($,"qL","mm",()=>A.ao("[&<\\u0001-\\u0008\\u000b\\u000c\\u000e-\\u001f\\u007f-\\u0084\\u0086-\\u009f]|]]>",!0))
s($,"qJ","mk",()=>A.ao("['&<\\n\\r\\t\\u0001-\\u0008\\u000b\\u000c\\u000e-\\u001f\\u007f-\\u0084\\u0086-\\u009f]",!0))
s($,"qy","mc",()=>A.ao('["&<\\n\\r\\t\\u0001-\\u0008\\u000b\\u000c\\u000e-\\u001f\\u007f-\\u0084\\u0086-\\u009f]',!0))
s($,"qF","k8",()=>A.lH(":A-Z_a-z\xc0-\xd6\xd8-\xf6\xf8-\u02ff\u0370-\u037d\u037f-\u1fff\u200c-\u200d\u2070-\u218f\u2c00-\u2fef\u3001-\ud7ff\uf900-\ufdcf\ufdf0-\ufffd\ud800\udc00-\udb7f\udfff",!1,null,!0))
s($,"qE","k7",()=>A.lH(":A-Z_a-z\xc0-\xd6\xd8-\xf6\xf8-\u02ff\u0370-\u037d\u037f-\u1fff\u200c-\u200d\u2070-\u218f\u2c00-\u2fef\u3001-\ud7ff\uf900-\ufdcf\ufdf0-\ufffd\ud800\udc00-\udb7f\udfff-.0-9\xb7\u0300-\u036f\u203f-\u2040",!1,null,!0))
s($,"qt","k6",()=>new A.iW().$0())
s($,"qS","mr",()=>new A.fU(new A.ja(),5,A.D(t.j7,A.at("l<J>")),A.at("fU<bZ,l<J>>")))})();(function nativeSupport(){!function(){var s=function(a){var m={}
m[a]=1
return Object.keys(hunkHelpers.convertToFastObject(m))[0]}
v.getIsolateTag=function(a){return s("___dart_"+a+v.isolateTag)}
var r="___dart_isolate_tags_"
var q=Object[r]||(Object[r]=Object.create(null))
var p="_ZxYxX"
for(var o=0;;o++){var n=s(p+"_"+o+"_")
if(!(n in q)){q[n]=1
v.isolateTag=n
break}}v.dispatchPropertyName=v.getIsolateTag("dispatch_record")}()
hunkHelpers.setOrUpdateInterceptorsByTag({SharedArrayBuffer:A.bX,ArrayBuffer:A.cN,ArrayBufferView:A.dM,DataView:A.dG,Float32Array:A.dH,Float64Array:A.dI,Int16Array:A.fi,Int32Array:A.dJ,Int8Array:A.fj,Uint16Array:A.fk,Uint32Array:A.fl,Uint8ClampedArray:A.dN,CanvasPixelArray:A.dN,Uint8Array:A.dO})
hunkHelpers.setOrUpdateLeafTags({SharedArrayBuffer:true,ArrayBuffer:true,ArrayBufferView:false,DataView:true,Float32Array:true,Float64Array:true,Int16Array:true,Int32Array:true,Int8Array:true,Uint16Array:true,Uint32Array:true,Uint8ClampedArray:true,CanvasPixelArray:true,Uint8Array:false})
A.cO.$nativeSuperclassTag="ArrayBufferView"
A.ez.$nativeSuperclassTag="ArrayBufferView"
A.eA.$nativeSuperclassTag="ArrayBufferView"
A.dK.$nativeSuperclassTag="ArrayBufferView"
A.eB.$nativeSuperclassTag="ArrayBufferView"
A.eC.$nativeSuperclassTag="ArrayBufferView"
A.dL.$nativeSuperclassTag="ArrayBufferView"})()
Function.prototype.$1=function(a){return this(a)}
Function.prototype.$2=function(a,b){return this(a,b)}
Function.prototype.$0=function(){return this()}
Function.prototype.$2$2=function(a,b){return this(a,b)}
Function.prototype.$3=function(a,b,c){return this(a,b,c)}
Function.prototype.$5=function(a,b,c,d,e){return this(a,b,c,d,e)}
Function.prototype.$1$1=function(a){return this(a)}
Function.prototype.$4=function(a,b,c,d){return this(a,b,c,d)}
Function.prototype.$8=function(a,b,c,d,e,f,g,h){return this(a,b,c,d,e,f,g,h)}
convertAllToFastObject(w)
convertToFastObject($);(function(a){if(typeof document==="undefined"){a(null)
return}if(typeof document.currentScript!="undefined"){a(document.currentScript)
return}var s=document.scripts
function onLoad(b){for(var q=0;q<s.length;++q){s[q].removeEventListener("load",onLoad,false)}a(b.target)}for(var r=0;r<s.length;++r){s[r].addEventListener("load",onLoad,false)}})(function(a){v.currentScript=a
var s=A.pt
if(typeof dartMainRunner==="function"){dartMainRunner(s,[])}else{s([])}})})()