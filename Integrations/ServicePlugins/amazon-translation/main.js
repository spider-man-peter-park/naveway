"use strict";

const service = require("./service");
const crypto = require("./crypto-js");
const defaultRegion = "us-east-1";
const regions = new Set("us-east-1 us-east-2 us-west-1 us-west-2 ap-east-1 ap-south-1 ap-northeast-2 ap-southeast-1 ap-southeast-2 ap-northeast-1 ca-central-1 eu-central-1 eu-west-1 eu-west-2 eu-west-3 eu-north-1 us-gov-west-1".split(" "));
const aliases = {"zh-Hans": "zh", "zh-Hant": "zh-TW", fil: "tl", nb: "no", pt: "pt", "pt-BR": "pt"};
const languages = "auto af ar bg bn ca cs da de el en es et fa fi fil fr he hi hr hu id is it ja kk ko lt lv ms nb nl pl pt pt-BR pt-PT ro ru sk sl sr sv sw ta te th tr uk ur vi zh-Hans zh-Hant".split(" ");

function signedHeaders(host, region, body) {
  const accessKey = service.required("key", "an AWS access key ID");
  const secret = service.required("secret", "an AWS secret access key");
  if (!/^[A-Z0-9]{10,128}$/.test(accessKey)) throw Error("Enter a valid AWS access key ID.");
  const token = String($option.token || "").trim();
  const date = new Date(Date.now()).toISOString().replace(/[:-]|\.\d{3}/g, "");
  const day = date.slice(0, 8);
  const headers = {
    "content-type": "application/x-amz-json-1.1",
    host,
    "x-amz-date": date,
    "x-amz-target": "AWSShineFrontendService_20170701.TranslateText"
  };
  if (token) headers["x-amz-security-token"] = token;
  const names = Object.keys(headers).sort();
  const signed = names.join(";");
  const canonical = ["POST", "/", "", names.map(name => name + ":" + headers[name]).join("\n"), "", signed,
    crypto.SHA256(body).toString()].join("\n");
  const scope = day + "/" + region + "/translate/aws4_request";
  const algorithm = "AWS4-HMAC-SHA256";
  const stringToSign = [algorithm, date, scope, crypto.SHA256(canonical).toString()].join("\n");
  const dateKey = crypto.HmacSHA256(day, "AWS4" + secret);
  const regionKey = crypto.HmacSHA256(region, dateKey);
  const serviceKey = crypto.HmacSHA256("translate", regionKey);
  const signingKey = crypto.HmacSHA256("aws4_request", serviceKey);
  const signature = crypto.HmacSHA256(stringToSign, signingKey).toString();
  delete headers.host;
  headers.Authorization = algorithm + " Credential=" + accessKey + "/" + scope +
    ", SignedHeaders=" + signed + ", Signature=" + signature;
  return headers;
}

exports.supportLanguages = () => languages;
exports.translate = async (query, finish) => {
  const region = String($option.region || "").trim().toLowerCase() || defaultRegion;
  if (!regions.has(region)) throw Error("Choose a region supported by Amazon Translate.");
  if (!languages.includes(query.from) || query.to === "auto" || !languages.includes(query.to)) {
    throw Error("Select languages supported by Amazon Translate.");
  }
  if ($data.fromUTF8(query.text).length > 10000) throw Error("Amazon Translate accepts up to 10,000 UTF-8 bytes per request.");
  const host = "translate." + region + ".amazonaws.com";
  const body = JSON.stringify({
    SourceLanguageCode: service.code(query.from, aliases), TargetLanguageCode: service.code(query.to, aliases), Text: query.text
  });
  const reply = await $http.request({
    method: "POST", url: "https://" + host + "/", header: signedHeaders(host, region, body),
    body, timeout: 25, cancelSignal: query.cancelSignal
  });
  const status = reply?.response?.statusCode;
  const result = reply?.data;
  const code = String(result?.__type || "").split("#").pop();
  if (status === 401 || status === 403 || ["AccessDeniedException", "UnrecognizedClientException", "InvalidSignatureException",
      "ExpiredTokenException", "IncompleteSignature", "MissingAuthenticationTokenException"].includes(code)) {
    throw Error("Amazon Translate denied the request. Check the AWS credentials and region.");
  }
  if (status === 429 || code === "TooManyRequestsException") throw Error("The provider rate-limited the request. Try again later.");
  if (code === "UnsupportedLanguagePairException") throw Error("The selected language pair is not supported.");
  if (status !== 200 || code) throw Error("The provider did not complete the translation.");
  const detected = service.nativeCode(result?.SourceLanguageCode, aliases);
  const from = query.from === "auto" && languages.includes(detected) ? detected : query.from;
  service.translated(finish, result?.TranslatedText, from, query.to);
};
