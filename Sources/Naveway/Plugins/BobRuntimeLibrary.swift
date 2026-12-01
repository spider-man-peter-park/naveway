enum BobRuntimeLibrary {
    static let source = #"""
    (() => {
      "use strict";
      const nativeEncode = globalThis.__bobEncode, nativeDecode = globalThis.__bobDecode;
      const nativeFile = globalThis.__bobFile, source = globalThis.__bobCryptoSource, random = globalThis.__bobRandom;
      for (const key of ["__bobEncode","__bobDecode","__bobFile","__bobCryptoSource","__bobRandom"]) delete globalThis[key];
      const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
      const maxBytes = 8 * 1024 * 1024;
      function checkSize(count) { if (count > maxBytes) throw Error("Binary data exceeds 8 MB."); }
      function from64(string) {
        const s = String(string).replace(/\s/g,"");
        checkSize(Math.floor(s.length * 3 / 4) - (s.endsWith("==") ? 2 : s.endsWith("=") ? 1 : 0));
        if (s.length % 4 !== 0 || /[^A-Za-z0-9+/=]/.test(s) || s.indexOf("=") >= 0 && !/^[^=]*={1,2}$/.test(s)) throw Error("Invalid base64.");
        const out = new Uint8Array(s.length / 4 * 3 - (s.endsWith("==") ? 2 : s.endsWith("=") ? 1 : 0));
        for (let i=0,j=0;i<s.length;i+=4) {
          const n=(alphabet.indexOf(s[i])<<18)|(alphabet.indexOf(s[i+1])<<12)|(Math.max(0,alphabet.indexOf(s[i+2]))<<6)|Math.max(0,alphabet.indexOf(s[i+3]));
          out[j++]=n>>16; if (j<out.length) out[j++]=n>>8; if (j<out.length) out[j++]=n;
        }
        return out;
      }
      function to64(bytes) {
        const parts=[]; let block="";
        for (let i=0;i<bytes.length;i+=3) {
          const n=(bytes[i]<<16)|((bytes[i+1] || 0)<<8)|(bytes[i+2] || 0);
          block+=alphabet[(n>>18)&63]+alphabet[(n>>12)&63]+(i+1<bytes.length?alphabet[(n>>6)&63]:"=")+(i+2<bytes.length?alphabet[n&63]:"=");
          if (block.length>=8192) {parts.push(block); block="";}
        }
        parts.push(block); return parts.join("");
      }
      const storage = new WeakMap();
      function data(bytes) {
        checkSize(bytes.length);
        const value = {
          get length() { return storage.get(value).length; },
          toByteArray: () => Array.from(storage.get(value)),
          toBase64: () => to64(storage.get(value)),
          toHex: upper => { const s = Array.from(storage.get(value), x=>x.toString(16).padStart(2,"0")).join(""); return upper ? s.toUpperCase() : s; },
          toUTF8: () => nativeDecode(value.toBase64()) ?? undefined,
          readUInt8: i => Number.isInteger(i) ? storage.get(value)[i] ?? 0 : 0,
          writeUInt8: (v,i) => { if (Number.isInteger(i) && i>=0 && i<value.length && Number.isInteger(v) && v>=0 && v<=255) storage.get(value)[i]=v; },
          subData: (start,end) => data(storage.get(value).slice(start,end)),
          appendData: other => {
            const tail=storage.get(other); if (!tail) throw Error("Expected $data.");
            checkSize(value.length+tail.length);
            const joined=new Uint8Array(value.length+tail.length); joined.set(storage.get(value)); joined.set(tail,value.length);
            storage.set(value,joined);
          }
        };
        storage.set(value,bytes); return Object.freeze(value);
      }
      globalThis.$data=Object.freeze({
        fromBase64: x=>data(from64(x)), fromUTF8: x=>data(from64(nativeEncode(String(x)))),
        fromHex: x=>{const s=String(x); checkSize(s.length/2); if(s.length%2||/[^a-f0-9]/i.test(s))throw Error("Invalid hex.");
          return data(Uint8Array.from({length:s.length/2},(_,i)=>parseInt(s.slice(2*i,2*i+2),16)));},
        fromByteArray: x=>{checkSize(x.length); return data(Uint8Array.from(x));},
        fromData: x=>data(storage.get(x).slice()), isData: x=>storage.has(x)
      });
      // CryptoJS 4.x requires a native source for random IVs and salts.
      globalThis.crypto=Object.freeze({getRandomValues(target) {
        if (!ArrayBuffer.isView(target) || target.byteLength>65536) throw Error("Invalid random byte request.");
        const buffer=new Uint8Array(target.buffer,target.byteOffset,target.byteLength);
        const bytes=random(buffer.length); if (bytes==null) throw Error("Secure random unavailable.");
        buffer.set(from64(bytes)); return target;
      }});
      let cryptoModule;
      function cryptoJS() {
        if (!cryptoModule) {
          const code=source(); if (!code) throw Error("The packaged crypto-js module is missing.");
          const module={exports:{}};
          new Function("module","exports","require",code)(module,module.exports,()=>{throw Error("Native modules unavailable.");});
          cryptoModule=module.exports;
        }
        return cryptoModule;
      }
      const tag = x=>Object.prototype.toString.call(x);
      const familiar = new Set(["string","number","boolean","symbol","function","array","date","set","map","weakset","weakmap","regexp","error"]);
      function type(x) {
        if (x===null) return "null";
        if (typeof x!=="object") return typeof x;
        const label=tag(x).slice(8,-1).toLowerCase(); return familiar.has(label)?label:"object";
      }
      function desc(x) {
        try { const t=type(x); if (["object","array","set","map"].includes(t)) return JSON.stringify(t==="set"||t==="map"?Array.from(x):x,null,4); return String(x); }
        catch(e) { return "Desc Error: "+e; }
      }
      function props(x) {
        const names=new Set(); for(let obj=x; obj!=null; obj=Object.getPrototypeOf(obj)) for(const key of Object.getOwnPropertyNames(obj)) names.add(key);
        return [...names];
      }
      const util=Object.freeze({type,tag,desc,props,detail:x=>"[type]: "+type(x)+",\n[tag]: "+tag(x)+",\n[desc]: "+desc(x),
        propsFiltered:x=>props(x).filter(k=>!Object.getOwnPropertyNames(Object.prototype).includes(k)),isNil:x=>x==null,
        get:(obj,path,fallback)=>{const steps=typeof path==="string"?[path]:path; if(!Array.isArray(steps))return fallback;
          for(const key of steps){if(obj==null||typeof obj!=="object"||typeof key!=="string")return fallback;obj=obj[key];}return obj??fallback;}});
      globalThis.$util=util;
      globalThis.$text=Object.freeze({base64Encode:x=>$data.fromUTF8(x).toBase64(),base64Decode:x=>$data.fromBase64(x).toUTF8(),
        URLEncode:x=>encodeURIComponent(String(x)),URLDecode:x=>decodeURIComponent(String(x)),
        MD5:x=>cryptoJS().MD5(String(x)).toString(),SHA1:x=>cryptoJS().SHA1(String(x)).toString(),SHA256:x=>cryptoJS().SHA256(String(x)).toString()});
      function file(op,path,extra={}) { return JSON.parse(nativeFile(JSON.stringify({op,path,...extra}))); }
      globalThis.$file=Object.freeze({
        read:path=>{const v=file("read",path);return typeof v==="string"?$data.fromBase64(v):undefined;},
        write:p=>!!(p && $data.isData(p.data) && file("write",p.path,{data:p.data.toBase64()})),
        delete:path=>!!file("delete",path),list:path=>file("list",path)??undefined,
        copy:p=>!!file("copy",p.src,{dst:p.dst}),move:p=>!!file("move",p.src,{dst:p.dst}),
        mkdir:path=>!!file("mkdir",path),exists:path=>!!file("exists",path),isDirectory:path=>!!file("isDirectory",path)
      });
      globalThis.__bobBuiltin=name=>name==="crypto-js"?cryptoJS():name==="$util"?util:undefined;
    })()
    """#
}
