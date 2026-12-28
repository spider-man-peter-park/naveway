"use strict";

const tencent = require("./tencent-cloud");
const regions = new Set("ap-bangkok ap-beijing ap-chengdu ap-chongqing ap-guangzhou ap-hongkong ap-seoul ap-shanghai ap-shanghai-fsi ap-shenzhen-fsi ap-singapore ap-tokyo eu-frankfurt na-ashburn na-siliconvalley".split(" "));

async function request(action, payload, cancelSignal) {
  const region = String($option.region || "").trim().toLowerCase() || "ap-guangzhou";
  if (!regions.has(region)) throw Error("Choose a region supported by Tencent Cloud Image Translation.");
  const credentials = tencent.credentials();
  credentials.token = String($option.token || "").trim();
  const provider = {product: "tmt", action, version: "2018-03-21", region, timeout: 30};
  const reply = await tencent.request(provider, JSON.stringify(payload), credentials, cancelSignal);
  const status = reply?.response?.statusCode;
  const result = reply?.data?.Response;
  const code = typeof result?.Error?.Code === "string" ? result.Error.Code : "";
  if (status === 401 || status === 403 || /^(AuthFailure|UnauthorizedOperation)(\.|$)/.test(code)) {
    throw Error("Tencent Cloud denied the request. Check the credentials and image translation permissions.");
  }
  if (status === 429 || /^RequestLimitExceeded(\.|$)/.test(code)) throw Error("The provider rate-limited the request. Try again later.");
  if (/^(UnsupportedOperation|InvalidParameterValue)\./.test(code)) {
    throw Error("Tencent Cloud does not support the selected image or language.");
  }
  if (/^(ResourcesSoldOut|ResourceUnavailable)(\.|$)/.test(code) ||
      ["FailedOperation.NoFreeAmount", "FailedOperation.UserNotRegistered", "FailedOperation.ServiceIsolate"].includes(code)) {
    throw Error("Check Tencent Cloud image translation activation and available quota.");
  }
  if (!(status >= 200 && status < 300) || !result || result.Error) {
    throw Error("Tencent Cloud could not translate the image.");
  }
  return result;
}

module.exports = {request};
