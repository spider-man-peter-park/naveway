"use strict";

const chat = require("./chat-completion");

const commonLanguages = {
  en: "English", "en-GB": "English", "en-US": "English",
  "zh-Hans": "Chinese", "zh-Hant": "Traditional Chinese",
  ru: "Russian", ja: "Japanese", ko: "Korean", es: "Spanish", fr: "French",
  pt: "Portuguese", "pt-BR": "Portuguese", "pt-PT": "Portuguese",
  de: "German", it: "Italian", th: "Thai", vi: "Vietnamese", id: "Indonesian",
  ms: "Malay", ar: "Arabic", hi: "Hindi", he: "Hebrew", ur: "Urdu", bn: "Bengali",
  pl: "Polish", nl: "Dutch", tr: "Turkish", km: "Khmer", cs: "Czech",
  sv: "Swedish", hu: "Hungarian", da: "Danish", fi: "Finnish", fil: "Tagalog"
};

const liteLanguages = {...commonLanguages, fa: "Persian"};
const fullLanguages = {
  ...commonLanguages, fa: "Western Persian",
  my: "Burmese", ta: "Tamil", ro: "Romanian", lo: "Lao", yue: "Cantonese", el: "Greek",
  uk: "Ukrainian", bg: "Bulgarian", sr: "Serbian", te: "Telugu", ca: "Catalan", hr: "Croatian",
  et: "Estonian", is: "Icelandic", kn: "Kannada", kk: "Kazakh", lv: "Latvian", lt: "Lithuanian",
  mr: "Marathi", nb: "Norwegian Bokmål", sk: "Slovak", sl: "Slovenian", sw: "Swahili"
};

function languagesFor(model) {
  return model === "qwen-mt-lite" ? liteLanguages : fullLanguages;
}

function languageName(languages, code) {
  return Object.prototype.hasOwnProperty.call(languages, code) ? languages[code] : undefined;
}

function buildBody(query, model, streaming) {
  const languages = languagesFor(model);
  const source = query.from === "auto" ? "auto" : languageName(languages, query.from);
  const target = languageName(languages, query.to);
  if (!source || !target) throw Error("Select languages supported by the Qwen-MT model and choose a specific target language.");
  if (source === target) throw Error("Choose a different source and target language.");
  return {
    model, stream: streaming,
    messages: [{role: "user", content: query.text}],
    translation_options: {source_lang: source, target_lang: target}
  };
}

module.exports = {
  supportLanguages: () => ["auto", ...Object.keys(languagesFor(String($option.model || "").trim()))],
  translate: (provider, query, finish) => chat.translate({
    ...provider, modelPattern: /^qwen-mt-(?:plus|flash|lite)$/,
    buildBody, format: "plain", cumulativeModel: "qwen-mt-plus"
  }, query, finish)
};
