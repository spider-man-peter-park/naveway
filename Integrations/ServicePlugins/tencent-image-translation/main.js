"use strict";

const tencent = require("./tencent-image");
const languages = {"zh-Hans": "zh", "zh-Hant": "zh-TW", "zh-HK": "zh-HK", en: "en", ja: "ja", ko: "ko",
  th: "th", vi: "vi", ru: "ru", de: "de", fr: "fr", ar: "ar", es: "es", it: "it", id: "id", ms: "ms", pt: "pt", tr: "tr"};

exports.supportLanguages = () => Object.keys(languages);
exports.imageTranslate = async (query, finish) => {
  if (!Object.hasOwn(languages, query.to)) throw Error("Select a target language supported by Tencent Cloud Image Translation.");
  const image = query.image?.toBase64();
  if (typeof image !== "string" || !image.length || image.length > 8 * 1024 * 1024 - 256) {
    throw Error("Choose a readable image within the Tencent Cloud upload limit.");
  }
  const mode = String($option.mode || "0");
  if (mode !== "0" && mode !== "1") throw Error("Choose a Tencent Cloud image translation mode.");
  const target = languages[query.to];
  const result = await tencent.request("ImageTranslateLLM", {Data: image, Target: target, Mode: Number(mode)}, query.cancelSignal);
  if (typeof result.Target === "string" && result.Target.toLowerCase() !== target.toLowerCase()) {
    throw Error("Tencent Cloud returned a translation in a different language.");
  }
  if (typeof result.TargetText !== "string" || !result.TargetText.trim()) throw Error("No translated text was returned.");
  if (typeof result.Data !== "string" || !result.Data.length) throw Error("Tencent Cloud returned no translated image.");
  finish({result: {sourceText: typeof result.SourceText === "string" ? result.SourceText : "",
    text: result.TargetText, imageBase64: result.Data}});
};
