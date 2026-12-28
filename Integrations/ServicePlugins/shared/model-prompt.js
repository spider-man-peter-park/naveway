"use strict";

const service = require("./service");
const generation = require("./model-generation");

const languages = {
  auto: "the detected language", en: "English", "zh-Hans": "Simplified Chinese", "zh-Hant": "Traditional Chinese",
  "zh-HK": "Traditional Chinese (Hong Kong)", fr: "French", de: "German", ja: "Japanese", ko: "Korean",
  es: "Spanish", "es-ES": "Spanish (Spain)", "es-MX": "Spanish (Mexico)", it: "Italian", pt: "Portuguese",
  "pt-BR": "Portuguese (Brazil)", "pt-PT": "Portuguese (Portugal)", "en-GB": "English (UK)", "en-US": "English (US)",
  ru: "Russian", ar: "Arabic", id: "Indonesian", vi: "Vietnamese", nl: "Dutch", pl: "Polish", th: "Thai",
  tr: "Turkish", sv: "Swedish", uk: "Ukrainian", bg: "Bulgarian", cs: "Czech", da: "Danish", el: "Greek",
  et: "Estonian", fi: "Finnish", he: "Hebrew", hi: "Hindi", hu: "Hungarian", lt: "Lithuanian", lv: "Latvian",
  nb: "Norwegian Bokmål", ro: "Romanian", sk: "Slovak", sl: "Slovenian", ms: "Malay", af: "Afrikaans",
  bn: "Bengali", bs: "Bosnian", ca: "Catalan", fa: "Persian", fil: "Filipino", hr: "Croatian", is: "Icelandic",
  kk: "Kazakh", km: "Khmer", kn: "Kannada", lo: "Lao", ml: "Malayalam", mr: "Marathi", my: "Burmese",
  pa: "Punjabi", sa: "Sanskrit", sr: "Serbian", "sr-Cyrl": "Serbian (Cyrillic)", "sr-Latn": "Serbian (Latin)",
  sw: "Swahili", ta: "Tamil", te: "Telugu", ur: "Urdu", yue: "Cantonese"
};

function resolve(query) {
  const mode = $option.promptMode ?? "translation";
  if (mode === "translation") {
    return {role: service.translationInstruction(query), user: query.text};
  }
  if (mode !== "custom") throw Error("Choose a supported prompt mode.");
  const from = query.detectFrom && query.detectFrom !== "auto" ? query.detectFrom : query.from;
  const to = query.detectTo && query.detectTo !== "auto" ? query.detectTo : query.to;
  const name = code => Object.hasOwn(languages, code) ? languages[code] : code;
  const values = {text: query.text, detectFromLang: name(from), detectToLang: name(to), detectFrom: from, detectTo: to};
  const tooLong = "The custom prompt is too long. Shorten the instructions or use fewer text variables.";
  let remaining = 1024 * 1024;
  function expand(template) {
    if (template.length > 8192) throw Error(tooLong);
    remaining -= template.length;
    if (remaining < 0) throw Error(tooLong);
    // Expand only the template. Source text and language names never become template syntax.
    return template.replace(/\$query\.(text|detectFromLang|detectToLang|detectFrom|detectTo)(?![A-Za-z0-9_])/g,
      (token, key) => {
        const value = values[key];
        remaining -= value.length - token.length;
        if (remaining < 0) throw Error(tooLong);
        return value;
      });
  }
  const role = String($option.rolePrompt || "");
  const user = String($option.userPrompt || "");
  return {role: role.trim() ? expand(role) : "", user: expand(user.trim() ? user : "$query.text")};
}

function chatBody(query, model, stream, roleName = "system") {
  const {role, user} = resolve(query);
  const messages = [];
  if (role) messages.push({role: roleName, content: role});
  messages.push({role: "user", content: user});
  return {model, stream, messages, ...generation.parameters(model)};
}

module.exports = {resolve, chatBody};
