"use strict";

const languages = ["auto", "en", "zh-Hans", "zh-Hant", "fr", "de", "ja", "ko", "es", "it", "pt", "ru", "ar", "nl", "pl", "th", "vi", "id"];

function required(key, label) {
  const value = String($option[key] || "").trim();
  if (!value) throw Error("Enter " + label + " in the service settings.");
  return value;
}

function code(language, table) {
  return table[language] || language;
}

function nativeCode(language, table) {
  const entry = Object.entries(table).find(([, value]) => value === language);
  return entry ? entry[0] : language;
}

function translated(finish, text, from, to) {
  if (typeof text !== "string" || !text.trim()) throw Error("The provider returned no translation.");
  finish({result: {from, to, toParagraphs: text.split("\n"), content: {format: "text", text}}});
}

async function post(url, header, body) {
  const response = await $http.request({method: "POST", url, header, body});
  const status = response.response && response.response.statusCode;
  if (!status || status < 200 || status >= 300) throw Error("The provider returned HTTP " + (status || "error") + ".");
  return response.data;
}

function plain(text) {
  const entities = {amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", "#39": "'"};
  return String(text || "").replace(/&(amp|lt|gt|quot|apos|#39|#\d+|#x[\da-f]+);/gi, (match, entity) => {
    if (Object.prototype.hasOwnProperty.call(entities, entity)) return entities[entity];
    const number = /^#x/i.test(entity) ? parseInt(entity.slice(2), 16) : parseInt(entity.slice(1), 10);
    return Number.isInteger(number) && number >= 0 && number <= 0x10ffff ? String.fromCodePoint(number) : match;
  });
}

module.exports = {languages, required, code, nativeCode, translated, post, plain};
