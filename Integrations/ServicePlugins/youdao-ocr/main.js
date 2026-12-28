"use strict";

const service = require("./service");
const cryptoJS = require("./crypto-js");
const supported = "auto en fr de ja ko es it pt ru ar id vi nl pl th tr sv uk bg cs da el et fi he hi hu is km kn lv lt ml mr ms my pa ro sk sl sw te ur".split(" ");
const languageCodes = Object.assign(Object.fromEntries(supported.map(code => [code, code])), {
  "zh-Hans": "zh-CHS", "zh-Hant": "zh-CHT", "en-US": "en", "en-GB": "en", "pt-BR": "pt", "pt-PT": "pt",
  nb: "no", fil: "tl", sr: "sr-Cyrl"
});

function boundingBox(value, width, height) {
  if (typeof value !== "string") return undefined;
  const fields = value.split(",").map(field => field.trim());
  if (fields.length !== 8 || !fields.every(field => /^\d+$/.test(field))) return undefined;
  const coordinates = fields.map(Number);
  if (!coordinates.every((number, index) => number <= (index % 2 === 0 ? width : height))) return undefined;
  const points = [0, 2, 4, 6].map(index => ({x: coordinates[index] / width, y: coordinates[index + 1] / height}));
  return {points};
}

exports.supportLanguages = () => Object.keys(languageCodes);
exports.supportBoundingBox = () => true;
exports.ocr = async function(query, finish) {
  const appKey = service.required("appID", "a Youdao application ID");
  const secret = service.required("secret", "a Youdao application secret");
  const language = query.from ?? "auto";
  if (!Object.hasOwn(languageCodes, language)) throw Error("Select a language supported by Youdao OCR.");
  const img = query.image?.toBase64();
  if (typeof img !== "string" || !img.length || img.length >= 1_000_000) throw Error("Choose an image under 1 MB after Base64 encoding for Youdao OCR.");
  const {pixelWidth: width, pixelHeight: height} = query;
  const hasDimensions = width != null || height != null;
  const supportedSize = [width, height].every(side => Number.isInteger(side) && side >= 11 && side <= 2047);
  if (hasDimensions && !supportedSize) throw Error("Youdao OCR accepts images from 11 to 2047 pixels on each side.");

  const input = img.length <= 20 ? img : img.slice(0, 10) + img.length + img.slice(-10);
  const curtime = String(Math.floor(Date.now() / 1000));
  const salt = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, "0")).join("");
  const sign = cryptoJS.SHA256(appKey + input + salt + curtime + secret).toString();
  const reply = await $http.request({method: "POST", url: "https://openapi.youdao.com/ocrapi", cancelSignal: query.cancelSignal,
    header: {"Content-Type": "application/x-www-form-urlencoded"}, body: {img, langType: languageCodes[language], appKey,
      salt, curtime, sign, signType: "v3", imageType: "1", detectType: "10012", docType: "json", column: "columns", rotate: "donot_rotate"}});
  const result = reply?.data?.Result;
  const status = reply?.response?.statusCode;
  if (!(status >= 200 && status < 300) || String(reply?.data?.errorCode) !== "0" || !Array.isArray(result?.regions)) {
    throw Error("Youdao OCR could not recognize the image. Check the application credentials and available quota.");
  }

  const includePosition = supportedSize && query.wantsOCRLayout !== false && result.orientation === "UP";
  const paragraphs = result.regions.map(region => {
    const texts = (Array.isArray(region?.lines) ? region.lines : []).flatMap(line => {
      if (typeof line?.text !== "string" || !line.text.trim()) return [];
      return [{text: line.text, boundingBox: includePosition ? boundingBox(line.boundingBox, width, height) : undefined}];
    });
    return {texts, boundingBox: includePosition ? boundingBox(region?.boundingBox, width, height) : undefined};
  }).filter(region => region.texts.length);
  if (!paragraphs.length) throw Error("No text was detected.");
  finish({result: {regionInfos: [{paragraphInfos: paragraphs}]}});
};
