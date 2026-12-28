"use strict";

const service = require("./service");
const tencent = require("./tencent-cloud");
const regions = new Set("ap-bangkok ap-beijing ap-chengdu ap-chongqing ap-guangzhou ap-hongkong ap-seoul ap-shanghai ap-singapore ap-tokyo eu-frankfurt na-ashburn na-siliconvalley".split(" "));
const chinese = ["zh", "zh-TW"];
const european = ["fr", "es", "it", "de", "tr", "ru", "pt"];
const southeastAsian = ["vi", "id", "th", "ms"];
const commonTargets = ["ja", "ko", ...european, ...southeastAsian, "ar"];
const chineseAndEnglish = [...chinese, "en"];
const directions = new Map([
  ["zh", ["zh-TW", "en", ...commonTargets]],
  ["zh-TW", ["zh", "en", ...commonTargets]],
  ["en", [...chinese, ...commonTargets, "hi"]],
  ["ja", [...chineseAndEnglish, "ko"]],
  ["ko", [...chineseAndEnglish, "ja"]],
  ...european.map(code => [code, [...chineseAndEnglish, ...european.filter(target => target !== code)]]),
  ...[...southeastAsian, "ar"].map(code => [code, chineseAndEnglish]),
  ["hi", ["en"]]
]);
const sourceAliases = {"zh-Hans": "zh", "zh-Hant": "zh-TW"};
const aliases = new Map([
  ["zh-hans", "zh"], ["zh-cn", "zh"], ["zh-sg", "zh"],
  ["zh-hant", "zh-TW"], ["zh-tw", "zh-TW"], ["zh-hk", "zh-TW"], ["zh-mo", "zh-TW"],
  ["en-gb", "en"], ["en-us", "en"], ["pt-br", "pt"], ["pt-pt", "pt"]
]);
const unavailable = "Tencent Cloud TextTranslate is unavailable for this request. Check legacy service access.";
const invalidPair = "Choose a language pair supported by Tencent Cloud Text Translation.";
const tooLong = "Shorten the source text to fewer than 6,000 characters for Tencent Cloud Text Translation.";

function providerLanguage(value) {
  if (typeof value !== "string") return undefined;
  const code = value.trim().replaceAll("_", "-").toLowerCase();
  return aliases.get(code) ?? code;
}

function translatedResponse(reply) {
  const status = reply?.response?.statusCode;
  const result = reply?.data?.Response;
  const code = typeof result?.Error?.Code === "string" ? result.Error.Code : "";
  if (status === 410 || ["ActionOffline", "InvalidAction", "UnauthorizedOperation.ActionNotFound"].includes(code)) {
    throw Error(unavailable);
  }
  if (status === 401 || status === 403 || /^(AuthFailure|UnauthorizedOperation)(\.|$)/.test(code)) {
    throw Error("Tencent Cloud denied text translation. Check the credentials and service permissions.");
  }
  if (status === 429 || /^RequestLimitExceeded(\.|$)/.test(code) || code === "LimitExceeded.LimitedAccessFrequency") {
    throw Error("The provider rate-limited the request. Try again later.");
  }
  if (code === "UnsupportedOperation.TextTooLong") throw Error(tooLong);
  if (/^UnsupportedOperation\.Unsupported(Source|Target)?Language$/i.test(code)) throw Error(invalidPair);
  if (code === "UnsupportedRegion") throw Error("Choose a region supported by Tencent Cloud Text Translation.");
  if (/^(ResourcesSoldOut|ResourceUnavailable)(\.|$)/.test(code) ||
      ["LimitExceeded", "FailedOperation.NoFreeAmount", "FailedOperation.UserNotRegistered", "FailedOperation.ServiceIsolate"].includes(code)) {
    throw Error("Check Tencent Cloud Text Translation activation and available quota.");
  }
  if (!(status >= 200 && status < 300) || !result || result.Error) {
    throw Error("Tencent Cloud could not translate the text.");
  }
  return result;
}

exports.supportLanguages = () => service.modelLanguages.filter(code => code === "auto" || directions.has(providerLanguage(code)));
exports.translate = async (query, finish) => {
  const automatic = !query.from || query.from === "auto";
  const source = providerLanguage(automatic ? query.detectFrom : query.from);
  const target = providerLanguage(query.to);
  if (automatic && !directions.has(source)) {
    throw Error("Select a source language supported by Tencent Cloud Text Translation.");
  }
  if (!directions.get(source)?.includes(target)) throw Error(invalidPair);
  if (typeof query.text !== "string" || !query.text.trim()) throw Error("Enter text to translate.");
  if (Array.from(query.text).length >= 6000) throw Error(tooLong);

  const region = String($option.region ?? "").trim().toLowerCase() || "ap-guangzhou";
  if (!regions.has(region)) throw Error("Choose a region supported by Tencent Cloud Text Translation.");
  const project = String($option.project ?? "").trim() || "0";
  const projectID = Number(project);
  if (!/^\d+$/.test(project) || !Number.isSafeInteger(projectID)) {
    throw Error("Enter a valid Tencent Cloud project ID.");
  }
  const credentials = tencent.credentials();
  credentials.token = String($option.token ?? "").trim();
  if (/[\u0000-\u001f\u007f]/.test(credentials.token)) {
    throw Error("Enter a valid Tencent Cloud session token.");
  }
  const provider = {product: "tmt", action: "TextTranslate", version: "2018-03-21", region, timeout: 30};
  const body = JSON.stringify({SourceText: query.text, Source: source, Target: target, ProjectId: projectID});
  const result = translatedResponse(await tencent.request(provider, body, credentials, query.cancelSignal));
  const reportedTarget = providerLanguage(result.Target);
  if (reportedTarget && reportedTarget !== target) throw Error("The provider returned an unexpected target language.");
  const reportedSource = providerLanguage(result.Source);
  const verifiedSource = directions.has(reportedSource) ? reportedSource : source;
  const sourceLanguage = automatic || verifiedSource !== source
    ? service.nativeCode(verifiedSource, sourceAliases) : query.from;
  service.translated(finish, result.TargetText, sourceLanguage, query.to);
};
