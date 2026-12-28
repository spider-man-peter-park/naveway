"use strict";

const service = require("./service");
const volcengine = require("./volcengine");
const provider = {host: "translate.volcengineapi.com", product: "translate", action: "TranslateText",
  version: "2020-06-01", contentType: "application/json"};
const codes = {"zh-Hans": "zh", "fil": "tl"};
const languages = ("auto en zh-Hans zh-Hant fr de ja ko es it pt ru ar nl pl th vi id tr sv uk bg cs da el et fi " +
  "he hi hu lt lv nb ro sl ms bn ca fa fil hr km kn lo ml mr my pa sr sw ta te ur").split(" ");

function checkResponse(status, error) {
  const code = typeof error?.Code === "string" ? error.Code : "";
  if (volcengine.isAccessError(status, code)) {
    throw Error("Volcengine denied the translation request. Check the access keys and translation permissions.");
  }
  if (status === 429 || code === "-429") throw Error("Volcengine rate-limited the translation request.");
  if (status === 415 || code === "-415") throw Error("Volcengine does not support this translation direction.");
  if (!(status >= 200 && status < 300) || error) throw Error("Volcengine could not complete the translation.");
}

exports.supportLanguages = () => languages;
exports.translate = async function(query, finish) {
  const from = query.from ?? "auto";
  if (!languages.includes(from) || query.to === "auto" || !languages.includes(query.to)) {
    throw Error("Select source and target languages supported by Volcengine Translate.");
  }
  if (typeof query.text !== "string" || !query.text.trim() || Array.from(query.text).length > 5000) {
    throw Error("Volcengine Translate accepts up to 5,000 characters per request.");
  }
  const payload = {TargetLanguage: service.code(query.to, codes), TextList: [query.text]};
  if (from !== "auto") payload.SourceLanguage = service.code(from, codes);
  const reply = await volcengine.request(provider, JSON.stringify(payload), query.cancelSignal);
  checkResponse(reply?.response?.statusCode, reply?.data?.ResponseMetadata?.Error);
  const items = reply?.data?.TranslationList;
  const item = Array.isArray(items) && items.length === 1 ? items[0] : undefined;
  const detected = item?.DetectedSourceLanguage;
  const source = from === "auto" && typeof detected === "string" ? service.nativeCode(detected, codes) : from;
  service.translated(finish, item?.Translation, source, query.to);
};
