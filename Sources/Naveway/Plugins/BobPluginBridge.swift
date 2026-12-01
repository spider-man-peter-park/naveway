enum BobPluginBridge {
    static let source = #"""
    (() => {
      "use strict";
      const job = JSON.parse(globalThis.__bobInput);
      const finish = globalThis.__bobDone, send = globalThis.__bobHTTP;
      const lifecycle=globalThis.__bobQueryLifecycle; delete globalThis.__bobQueryLifecycle;
      const sendStream = globalThis.__bobStreamHTTP;
      delete globalThis.__bobStreamHTTP;
      const setDeadline=globalThis.__bobDeadline; delete globalThis.__bobDeadline;
      const partial = globalThis.__bobPartial;
      delete globalThis.__bobPartial;
      const builtin = globalThis.__bobBuiltin;
      delete globalThis.__bobBuiltin;
      delete globalThis.__bobInput;
      delete globalThis.__bobDone;
      delete globalThis.__bobHTTP;
      const service = job.service, info = service.package.info, scripts = service.package.scripts;
      const options = Object.create(null);
      for (const field of info.options || []) options[field.identifier] = field.defaultValue || "";
      Object.assign(options, service.options, job.sessionOptions);
      globalThis.$option = Object.freeze(options);
      globalThis.$info = Object.freeze(service.package.originalManifest ? JSON.parse(service.package.originalManifest) : info);
      globalThis.console = Object.freeze({log() {}, info() {}, warn() {}, error() {}, debug() {}});
      globalThis.$log = Object.freeze({info() {}, warn() {}, error() {}});
      const blob = value => $data.fromBase64(value);
      function request(params, streaming = false) {
        if (!params || typeof params.url !== "string") throw Error("A URL is required.");
        const spec = {timeout: params.timeout, method: params.method, url: params.url, header: params.header, body: params.body};
        if (streaming && params.files != null) throw Error("Streaming requests cannot upload multipart files.");
        if (params.files?.length) {
          spec.files = params.files.map(x => {
            if (!$data.isData(x.data)) throw Error("A multipart file requires $data.");
            return {name:x.name,filename:x.filename,"content-type":x["content-type"] || "application/octet-stream",data:x.data.toBase64()};
          });
        }
        if (spec.body && typeof spec.body.toBase64 === "function") {
          spec.bodyBase64 = spec.body.toBase64(); delete spec.body;
        }
        let callbackError;
        const encoded = JSON.stringify(spec);
        let aborted=false;
        const subscription=params.cancelSignal?.subscribe(()=>{aborted=true;});
        const check=()=>lifecycle.pump() || aborted;
        let response;
        try {
          response = JSON.parse(streaming ? sendStream(encoded, (base64,text) => {
            try {
              if (typeof params.streamHandler === "function") params.streamHandler({rawData:blob(base64),text});
              return true;
            } catch (error) { callbackError=error; return false; }
          },check) : send(encoded,check));
        } finally {subscription?.dispose();}
        if (callbackError) throw callbackError;
        if (response.base64 !== undefined) {
          response.rawData = blob(response.base64);
          const string = response.rawData.toUTF8();
          try { response.data = string == null ? response.rawData : JSON.parse(string); }
          catch (_) { response.data = string == null ? response.rawData : string; }
          delete response.base64;
        }
        if (typeof params.handler === "function") { params.handler(response); return; }
        return response.error ? Promise.reject(Object.assign(Error(response.error.message),response.error)) : Promise.resolve(response);
      }
      globalThis.$http = Object.freeze({request: p => request(p), streamRequest: p => request(p,true), get: p => request({...p, method: "GET"}), post: p => request({...p, method: "POST"})});
      const cache = Object.create(null);
      const own = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
      function resolve(path, parent) {
        if (typeof path !== "string" || path.includes("\\")) throw Error("Unsupported module path.");
        const parts = path.startsWith(".") ? parent.split("/").slice(0,-1) : [];
        for (const part of path.split("/")) {
          if (!part || part === ".") continue;
          if (part === "..") { if (!parts.length) throw Error("Module is outside the plugin."); parts.pop(); }
          else parts.push(part);
        }
        const key = parts.join("/");
        for (const candidate of [key, key+".js", key+"/index.js"]) if (own(scripts,candidate)) return candidate;
        throw Error("Module unavailable: "+path);
      }
      function load(name) {
        if (own(cache,name)) return cache[name].exports;
        const mod = {exports: {}}; cache[name] = mod;
        const entries = ["supportLanguages", "translate", "ocr", "tts", "pluginValidate", "pluginTimeoutInterval"];
        const capture = entries.map(k => k+":(typeof "+k+"==='function'?"+k+":undefined)").join(",");
        const entry = new Function("module","exports","require","__filename","__dirname", scripts[name]+"\n;return {"+capture+"};");
        const requireModule = path => {
          if (path === "crypto-js" || path === "$util") return builtin(path);
          return load(resolve(path,name));
        };
        const filename = "/" + name;
        const declared = entry(mod,mod.exports,requireModule,filename,filename.slice(0,filename.lastIndexOf("/")) || "/");
        if (name === "main.js") for (const key of entries) {
          if (typeof mod.exports[key] !== "function" && typeof declared[key] === "function") mod.exports[key] = declared[key];
        }
        return mod.exports;
      }
      let completed = false;
      const reply = object => {
        if (completed) return;
        completed = true;
        lifecycle.finish();
        finish(JSON.stringify(object));
      };
      const fail = error => reply({error: String(error && error.message || error || "Plugin error.").slice(0,1200)});
      try {
        const api = load("main.js"), kind = info.category;
        if (typeof api.supportLanguages !== "function" || typeof api[kind] !== "function")
          throw Error("Missing supportLanguages() or "+kind+"() in main.js.");
        const languages = api.supportLanguages();
        if (!Array.isArray(languages) || !languages.length || !languages.every(x => typeof x === "string" && x.length <= 32))
          throw Error("Invalid supported language list.");
        const hasValidation=typeof api.pluginValidate==="function";
        let declaredTimeout=60;
        if (typeof api.pluginTimeoutInterval==="function") {
          try { const seconds=api.pluginTimeoutInterval(); if(Number.isFinite(seconds)) declaredTimeout=Math.max(30,Math.min(300,seconds)); } catch(_) {}
        }
        if (job.inspect) { reply({languages,hasValidation,declaredTimeout}); return; }
        if (job.validate) {
          if (!hasValidation) throw Error("This plugin has no validation hook.");
          const p=api.pluginValidate(value=>{
            if(!value || typeof value.result!=="boolean") {fail("The plugin returned an invalid validation result.");return;}
            const error=value.error || {};
            reply({validation:{passed:value.result && !value.error,message:typeof error.message==="string"?error.message.slice(0,1200):undefined,
               troubleshootingLink:typeof error.troubleshootingLink==="string"?error.troubleshootingLink.slice(0,2048):undefined}});
          });
          if(p && typeof p.catch==="function") p.catch(fail);
          return;
        }
        setDeadline(declaredTimeout);
        const known = code => code === "auto" || languages.includes(code);
        const expected = kind === "translate" ? [job.from,job.to] : [kind === "tts" ? job.detectFrom : job.from];
        if (!expected.every(known)) throw Error("Unsupported input or output language.");
        const splitLines = text => text.split(/\r\n|\r|\n/);
        const nonblank = line => line.trim().length !== 0;
        function translationContent(result) {
          let format, text;
          if (Object.prototype.hasOwnProperty.call(result, "content")) {
            const modern = result.content;
            if (!modern || typeof modern !== "object") throw Error("Invalid translation content.");
            format = modern.format === undefined ? "plain" : modern.format;
            text = modern.text;
          } else {
            if (!Array.isArray(result.toParagraphs) || !result.toParagraphs.every(x => typeof x === "string"))
              throw Error("Missing translated text.");
            const paragraphs = result.toParagraphs.filter(x => x.length > 0);
            format = paragraphs.length === 1 ? "plain" : "lines";
            text = paragraphs.join("\n");
          }
          if (format !== "plain" && format !== "markdown" && format !== "lines")
            throw Error("This version does not support the translation format.");
          if (typeof text !== "string" || !text.length) throw Error("Missing translated text.");
          if (format === "lines") {
            const lines = splitLines(text).filter(nonblank), source = splitLines(job.text);
            if (!lines.length) throw Error("Missing translated text.");
            if (lines.length !== source.filter(nonblank).length) text = lines.join("\n");
            else {
              let index = 0;
              text = source.map(line => nonblank(line) ? lines[index++] : "").join("\n");
            }
          }
          return {text, format};
        }
        function dictionaryEntry(value) {
          if (!value || typeof value !== "object") return null;
          const string = v => typeof v === "string" ? v.slice(0, 8192).trim() : "";
          const array = v => Array.isArray(v) ? v.slice(0, 64) : [];
          const groups = [];
          let remaining = 131072;
          function group(label, values) {
            if (groups.length >= 256 || remaining <= 0) return;
            const name = string(label);
            const lines = array(values).map(string).filter(Boolean);
            if (!lines.length) return;
            const cost = name.length + lines.reduce((sum, v) => sum + v.length, 0);
            if (cost > remaining) return;
            remaining -= cost;
            groups.push({label: name, values: lines});
          }
          const word = string(value.word);
          for (const p of array(value.phonetics)) if (p) group(string(p.type).toUpperCase(), [p.value]);
          for (const p of array(value.parts)) if (p) group(p.part, p.means);
          for (const e of array(value.exchanges)) if (e) group(e.name, e.words);
          for (const r of array(value.relatedWordParts)) if (r) {
            const items = array(r.words).filter(w => w && string(w.word)).map(w =>
              [string(w.word), ...array(w.means).map(string).filter(Boolean)].join(" · "));
            group(r.part, items);
          }
          for (const a of array(value.additions)) if (a) group(a.name, [a.value]);
          return word || groups.length ? {word, groups} : null;
        }
        const collect = envelope => {
          try {
            if (!envelope || envelope.error) { fail(envelope && envelope.error); return; }
            const result = envelope.result;
            if (!result || typeof result !== "object") throw Error("Missing plugin result.");
            if (kind === "translate") {
              const dictionary = dictionaryEntry(result.toDict);
              const hasText = result.content != null || (Array.isArray(result.toParagraphs) && result.toParagraphs.some(p => typeof p === "string" && p.length));
              const content = dictionary && !hasText ? {format: "plain", text: [dictionary.word,
                ...dictionary.groups.map(g => [g.label, ...g.values].filter(Boolean).join(" · "))].filter(Boolean).join("\n")} : translationContent(result);
              reply({...content, dictionary: dictionary || undefined, sourceLanguage: typeof result.from === "string" ? result.from : undefined,
                     targetLanguage: typeof result.to === "string" ? result.to : undefined});
            } else if (kind === "ocr") {
              const blocks = result.texts || (result.regionInfos || []).flatMap(r => (r.paragraphInfos || []).flatMap(p => p.texts || []));
              if (!Array.isArray(blocks) || !blocks.length || !blocks.every(x => x && typeof x.text === "string")) throw Error("Missing OCR lines.");
              reply({text: blocks.map(x => x.text).join("\n")});
            } else {
              if (typeof result.value !== "string" || !result.value.length) throw Error("Missing audio.");
              if (result.type === "base64") reply({audio: result.value});
              else if (result.type === "url") {
                const response = JSON.parse(send(JSON.stringify({method:"GET",url:result.value}),lifecycle.pump));
                if (!response.base64 || response.response.statusCode < 200 || response.response.statusCode >= 300) throw Error(response.error?.message || "Audio download failed.");
                reply({audio: response.base64});
              } else throw Error("Unsupported audio result.");
            }
          } catch (error) { fail(error); }
        };
        let query;
        if (kind === "translate") query = {text:job.text, originalText:job.text, from:job.from, to:job.to,
          detectFrom:job.detectFrom, detectTo:job.to, cancelSignal:lifecycle.querySignal, onCompletion:collect, onStream(result) {
            if (completed || !result || result.content?.text === "" ||
                (!result.content && Array.isArray(result.toParagraphs) && result.toParagraphs.every(s => s === ""))) return;
            const content = translationContent(result);
            partial(JSON.stringify({...content,detectedSourceLanguage:result.from,reportedTargetLanguage:result.to}));
          }};
        if (kind === "ocr") query = {image:blob(job.image),from:job.from,detectFrom:job.detectFrom,
          pixelWidth:job.pixelWidth,pixelHeight:job.pixelHeight};
        if (kind === "tts") query = {text:job.text, lang:job.detectFrom};
        const promise = api[kind](query,collect);
        if (promise && typeof promise.catch === "function") promise.catch(fail);
      } catch (error) { fail(error); }
    })()
    """#
}
