"use strict";

const service = require("./service");
const crypto = require("./crypto-js");
const endpoints = {"cn-hangzhou": "mt.cn-hangzhou.aliyuncs.com", "ap-southeast-1": "mt.ap-southeast-1.aliyuncs.com"};
const aliases = {"zh-Hans": "zh", "zh-Hant": "zh-tw", fil: "tl", nb: "no"};
const languages = "auto af ar bg bn ca cs da de el en es et fa fi fil fr he hi hr hu id is it ja kk ko lt lv ms nb nl pl pt ro ru sk sl sr sv sw ta te th tr uk ur vi zh-Hans zh-Hant".split(" ");
const escaped = value => encodeURIComponent(value).replace(/[!'()*]/g, character =>
  "%" + character.charCodeAt(0).toString(16).toUpperCase().padStart(2, "0"));

function signedHeaders(host, body) {
  const id = service.required("key", "an Alibaba Cloud AccessKey ID");
  const secret = service.required("secret", "an Alibaba Cloud AccessKey secret");
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(id)) throw Error("Enter a valid Alibaba Cloud AccessKey ID.");
  const token = String($option.token || "").trim();
  const nonce = globalThis.crypto.getRandomValues(new Uint8Array(16));
  const bodyHash = crypto.SHA256(body).toString();
  const headers = {
    "content-type": "application/x-www-form-urlencoded",
    host,
    "x-acs-action": "TranslateGeneral",
    "x-acs-content-sha256": bodyHash,
    "x-acs-date": new Date(Date.now()).toISOString().replace(/\.\d{3}Z$/, "Z"),
    "x-acs-signature-nonce": Array.from(nonce, byte => byte.toString(16).padStart(2, "0")).join(""),
    "x-acs-version": "2018-10-12"
  };
  if (token) headers["x-acs-security-token"] = token;
  const names = Object.keys(headers).sort();
  const signed = names.join(";");
  const canonical = ["POST", "/", "", names.map(name => name + ":" + headers[name]).join("\n"),
    "", signed, bodyHash].join("\n");
  const algorithm = "ACS3-HMAC-SHA256";
  const signature = crypto.HmacSHA256(algorithm + "\n" + crypto.SHA256(canonical).toString(), secret).toString();
  delete headers.host;
  headers.Authorization = algorithm + " Credential=" + id + ",SignedHeaders=" + signed + ",Signature=" + signature;
  return headers;
}

exports.supportLanguages = () => languages;
exports.translate = async (query, finish) => {
  const region = String($option.region || "").trim().toLowerCase() || "cn-hangzhou";
  if (!Object.hasOwn(endpoints, region)) throw Error("Choose a region supported by Alibaba Cloud Machine Translation.");
  if (!languages.includes(query.from) || query.to === "auto" || !languages.includes(query.to)) {
    throw Error("Select languages supported by Alibaba Cloud Machine Translation.");
  }
  if (Array.from(query.text).length > 5000) throw Error("Alibaba Cloud Machine Translation accepts up to 5,000 characters per request.");
  const host = endpoints[region];
  const fields = {
    FormatType: "text", Scene: "general", SourceLanguage: service.code(query.from, aliases),
    SourceText: query.text, TargetLanguage: service.code(query.to, aliases)
  };
  const body = Object.entries(fields).map(([name, value]) => name + "=" + escaped(value)).join("&");
  const reply = await $http.request({
    method: "POST", url: "https://" + host + "/", header: signedHeaders(host, body),
    body, timeout: 25, cancelSignal: query.cancelSignal
  });
  const status = reply?.response?.statusCode;
  const result = reply?.data?.TranslateGeneralResponse ?? reply?.data;
  if (status === 401 || status === 403) throw Error("Alibaba Cloud denied the request. Check the AccessKey and service access.");
  if (status === 429) throw Error("The provider rate-limited the request. Try again later.");
  if (String(result?.Code) === "10005") throw Error("The selected language pair is not supported.");
  if (status !== 200 || String(result?.Code) !== "200") throw Error("The provider did not complete the translation.");
  const detected = service.nativeCode(result?.Data?.DetectedLanguage, aliases);
  const from = query.from === "auto" && languages.includes(detected) ? detected : query.from;
  service.translated(finish, result?.Data?.Translated, from, query.to);
};
