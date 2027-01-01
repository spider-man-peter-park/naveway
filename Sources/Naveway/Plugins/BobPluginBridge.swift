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
        const entries = ["supportLanguages", "translate", "ocr", "tts", "imageTranslate", "pluginValidate", "pluginTimeoutInterval", "supportBoundingBox"];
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
        if (job.inspect) {
          let supportsOCRBounds;
          if (kind === "ocr") {
            supportsOCRBounds = false;
            try { supportsOCRBounds = typeof api.supportBoundingBox === "function" && api.supportBoundingBox() === true; }
            catch (_) {}
          }
          reply({languages,hasValidation,declaredTimeout,supportsOCRBounds}); return;
        }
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
        function translationCode(code) {
          if (known(code)) return code;
          const lower = code.toLowerCase();
          const match = languages.find(language => language.toLowerCase() === lower);
          if (match) return match;
          const fallback = {"pt-br":"pt","pt-pt":"pt","en-gb":"en","en-us":"en","es-es":"es","es-mx":"es","zh-hk":"zh-Hant"};
          const base = Object.hasOwn(fallback, lower) ? fallback[lower] : undefined;
          return base && languages.includes(base) ? base : code;
        }
        const from = kind === "translate" ? translationCode(job.from) : job.from;
        const variant = kind === "translate" && job.systemTargetVariant
          ? languages.find(code => code.toLowerCase() === job.systemTargetVariant.toLowerCase()) : undefined;
        const to = kind === "translate" ? (variant || translationCode(job.to)) : job.to;
        const expected = kind === "translate" ? [from,to] : [kind === "tts" ? job.detectFrom : job.from];
        if (kind === "imageTranslate" ? job.to === "auto" || !languages.includes(job.to) : !expected.every(known))
          throw Error("Unsupported input or output language.");
        if (kind === "translate" && from === to && job.from !== (job.systemTargetVariant || job.to))
          throw Error("The selected language pair is not supported.");
        function replyCode(value, requested) {
          if (typeof value !== "string") return undefined;
          return value.toLowerCase() === requested.toLowerCase() ? requested : value;
        }
        function reportedTarget(value) {
          if (typeof value === "string" && value !== "auto") return replyCode(value, variant ? job.systemTargetVariant : job.to);
          if (variant) return job.systemTargetVariant;
          return job.to.toLowerCase() !== to.toLowerCase() ? to : undefined;
        }
        const splitLines = text => text.split(/\r\n|\r|\n/);
        const nonblank = line => line.trim().length !== 0;
        let lastTranslationUpdate;
        let streamFormat = "plain";
        let splitThinkTag = false;
        function displayReasoning(value) {
          if (typeof value !== "string") return undefined;
          return value.slice(0, 65536).replace(/[\uD800-\uDBFF]$/, "").trim() || undefined;
        }
        function withoutPartialTag(text) {
          for (const tag of ["<think>", "</think>"]) {
            for (let length = tag.length - 1; length > 0; length--) {
              if (text.endsWith(tag.slice(0, length))) return text.slice(0, -length);
            }
          }
          return text;
        }
        function splitReasoning(text, streaming) {
          // A closing tag inside another block must not expose the remainder
          // of the outer block in the preview, final text or saved history.
          const visible = [], thoughts = [];
          let depth = 0, start = 0;
          for (const match of text.matchAll(/<\/?think>/g)) {
            const opening = match[0] === "<think>";
            if (!opening && !depth) throw Error("The plugin returned an unfinished reasoning block.");
            (depth ? thoughts : visible).push(text.slice(start, match.index));
            if (opening && !depth && thoughts.length) thoughts.push("\n");
            depth += opening ? 1 : -1;
            start = match.index + match[0].length;
          }
          if (depth && !streaming) throw Error("The plugin returned an unfinished reasoning block.");
          const tail = text.slice(start);
          (depth ? thoughts : visible).push(streaming ? withoutPartialTag(tail) : tail);
          return {text: visible.join(""), reasoning: displayReasoning(thoughts.join(""))};
        }
        function translationContent(result, streaming = false) {
          const isModern = Object.prototype.hasOwnProperty.call(result, "content");
          const info = result.thinkInfo;
          if (typeof info?.splitThinkTag === "boolean") splitThinkTag = info.splitThinkTag;
          let format, text;
          if (isModern) {
            const modern = result.content;
            if (!modern || typeof modern !== "object") throw Error("Invalid translation content.");
            format = modern.format === undefined ? (streaming ? streamFormat : "plain") : modern.format;
            text = modern.text;
          } else if (Object.prototype.hasOwnProperty.call(result, "toParagraphs")) {
            if (!Array.isArray(result.toParagraphs) || !result.toParagraphs.every(x => typeof x === "string"))
              throw Error("Missing translated text.");
            const paragraphs = result.toParagraphs.filter(x => x.length > 0);
            format = paragraphs.length === 1 ? "plain" : "lines";
            text = paragraphs.join("\n");
          } else if (streaming) {
            const reasoning = displayReasoning(info?.content);
            return reasoning ? {...(lastTranslationUpdate ?? {text: "", format: streamFormat}), reasoning} : undefined;
          } else {
            throw Error(displayReasoning(info?.content) ? "The provider returned reasoning without a translation." : "Missing translated text.");
          }
          if (format !== "plain" && format !== "markdown" && format !== "lines")
            throw Error("This version does not support the translation format.");
          if (streaming) streamFormat = format;
          if (typeof text !== "string") throw Error("Missing translated text.");
          const parsed = splitThinkTag && (!isModern || format !== "lines") ? splitReasoning(text, streaming) : {text};
          text = parsed.text;
          const reasoning = displayReasoning(info?.content) ?? parsed.reasoning ?? lastTranslationUpdate?.reasoning;
          if (!nonblank(text)) {
            if (!streaming) throw Error(reasoning ? "The provider returned reasoning without a translation." : "Missing translated text.");
            return reasoning ? {text: "", format, reasoning} : undefined;
          }
          if (format === "lines") {
            const lines = splitLines(text).filter(nonblank), source = splitLines(job.text);
            if (lines.length !== source.filter(nonblank).length) text = lines.join("\n");
            else {
              let index = 0;
              text = source.map(line => nonblank(line) ? lines[index++] : "").join("\n");
            }
          }
          return {text, format, reasoning};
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
        function exportOCRLayout(result, lines) {
          let remainingNodes = 768, remainingCharacters = 256 * 1024;
          function children(input, convert) {
            if (!Array.isArray(input)) return [];
            remainingNodes -= input.length;
            if (remainingNodes < 0) throw Error("The OCR layout has too many elements.");
            return input.map(convert);
          }
          function bounds(value) {
            const points = value?.boundingBox?.points;
            const coordinate = number => Number.isFinite(number) && number >= 0 && number <= 1;
            if (!Array.isArray(points) || points.length !== 4 ||
                !Array.from(points).every(point => point && coordinate(point.x) && coordinate(point.y))) return undefined;
            const [first, second, ...others] = points;
            if (new Set(points.map(point => point.x + ":" + point.y)).size !== 4 ||
                !others.some(point => Math.abs((second.x - first.x) * (point.y - first.y) -
                                             (second.y - first.y) * (point.x - first.x)) > 1e-12)) return undefined;
            const x = points.map(point => point.x), y = points.map(point => point.y);
            return {minX: Math.min(...x), minY: Math.min(...y), maxX: Math.max(...x), maxY: Math.max(...y)};
          }
          function line(value) {
            if (!value || typeof value.text !== "string") throw Error("Missing OCR lines.");
            remainingCharacters -= value.text.length;
            if (remainingCharacters < 0) throw Error("The OCR layout contains too much text.");
            return {text: value.text, bounds: bounds(value)};
          }
          if (lines) return {lines: children(lines, line)};
          return {regions: children(result.regionInfos, region => ({
            bounds: bounds(region),
            paragraphs: children(region?.paragraphInfos, paragraph => ({
              bounds: bounds(paragraph), lines: children(paragraph?.texts, line)
            }))
          }))};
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
                ...dictionary.groups.map(g => [g.label, ...g.values].filter(Boolean).join(" · "))].filter(Boolean).join("\n"),
                reasoning: displayReasoning(result.thinkInfo?.content) ?? lastTranslationUpdate?.reasoning} : translationContent(result);
              reply({...content, dictionary: dictionary || undefined, sourceLanguage: replyCode(result.from, job.from),
                     targetLanguage: reportedTarget(result.to)});
            } else if (kind === "ocr") {
              // Some plugins initialize texts to [] even when the result is grouped by region.
              const texts = result.texts;
              if (texts != null && !Array.isArray(texts)) throw Error("Missing OCR lines.");
              const lines = texts?.length ? texts : undefined;
              if (job.wantsOCRLayout) { reply({ocrLayout: exportOCRLayout(result, lines)}); return; }
              const blocks = lines || (result.regionInfos || []).flatMap(r => (r.paragraphInfos || []).flatMap(p => p.texts || []));
              if (!Array.isArray(blocks) || !blocks.length || !blocks.every(x => x && typeof x.text === "string")) throw Error("Missing OCR lines.");
              reply({text: blocks.map(x => x.text).join("\n")});
            } else if (kind === "imageTranslate") {
              const {sourceText, text, imageBase64} = result;
              if (typeof sourceText !== "string" || sourceText.length > 256 * 1024 ||
                  typeof text !== "string" || !text.trim() || text.length > 256 * 1024 ||
                  typeof imageBase64 !== "string" || !imageBase64.length || imageBase64.length > 9 * 1024 * 1024)
                throw Error("The image translation service returned an invalid result.");
              reply({imageTranslation: {sourceText, text, image: imageBase64}});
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
        if (kind === "translate") query = {text:job.text, originalText:job.text, from,
          to:job.automaticallySelectedTarget ? "auto" : to,
          detectFrom:translationCode(job.detectFrom), detectTo:to, cancelSignal:lifecycle.querySignal, onCompletion:collect, onStream(result) {
            if (completed || !result) return;
            const content = translationContent(result, true);
            if (!content) return;
            lastTranslationUpdate = content;
            partial(JSON.stringify({...content,detectedSourceLanguage:replyCode(result.from, job.from),
              reportedTargetLanguage:reportedTarget(result.to)}));
          }};
        if (kind === "ocr") query = {image:blob(job.image),from:job.from,detectFrom:job.detectFrom,
          pixelWidth:job.pixelWidth,pixelHeight:job.pixelHeight,wantsOCRLayout:job.wantsOCRLayout === true,cancelSignal:lifecycle.querySignal};
        if (kind === "imageTranslate") query = {image:blob(job.image),to:job.to,cancelSignal:lifecycle.querySignal};
        if (kind === "tts") query = {text:job.text, lang:job.detectFrom,cancelSignal:lifecycle.querySignal};
        const promise = api[kind](query,collect);
        if (promise && typeof promise.catch === "function") promise.catch(fail);
      } catch (error) { fail(error); }
    })()
    """#
}
