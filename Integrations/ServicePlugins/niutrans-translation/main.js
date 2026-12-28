"use strict";

const service = require("./service");
const aliases = {"zh-Hans": "zh", "zh-Hant": "cht"};
const languages = [
  "auto", "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "pt", "pt-BR", "it", "ru", "ar", "nl", "th", "vi", "id",
  "ms", "tr", "pl", "hi", "fa", "uk", "cs", "da", "el", "fi", "he", "hu", "ro", "sv", "bg", "bn", "hr", "lt", "lv",
  "sk", "sl", "et", "sw", "ta", "te", "ur", "af", "kk", "km", "lo", "my"
];

exports.supportLanguages = () => languages;
exports.translate = async (query, finish) => {
  const key = service.required("key", "a NiuTrans API key");
  if (!languages.includes(query.from) || query.to === "auto" || !languages.includes(query.to)) {
    throw Error("Select languages supported by NiuTrans.");
  }
  if (Array.from(query.text).length > 5000) throw Error("NiuTrans accepts up to 5,000 characters per request.");
  const reply = await $http.request({
    method: "POST", url: "https://api.niutrans.com/NiuTransServer/translation", cancelSignal: query.cancelSignal,
    header: {"Content-Type": "application/x-www-form-urlencoded"},
    body: {from: service.code(query.from, aliases), to: service.code(query.to, aliases), src_text: query.text, apikey: key}
  });
  const status = reply?.response?.statusCode;
  const result = reply?.data;
  if (status === 401 || status === 403) throw Error("NiuTrans denied the request. Check the API key.");
  if (status === 429) throw Error("The provider rate-limited the request. Try again later.");
  if (status !== 200 || (result?.error_code != null && String(result.error_code) !== "0") || result?.error_msg) {
    throw Error("The provider did not complete the translation.");
  }
  const detected = service.nativeCode(result?.from, aliases);
  const from = query.from === "auto" && languages.includes(detected) ? detected : query.from;
  service.translated(finish, result?.tgt_text, from, query.to);
};
