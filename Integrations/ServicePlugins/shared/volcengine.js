"use strict";

const service = require("./service");
const crypto = require("./crypto-js");

function request({host, product, action, version, contentType}, body, cancelSignal) {
  const id = service.required("key", "a Volcengine Access Key ID");
  const secret = service.required("secret", "a Volcengine Secret Access Key");
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(id)) throw Error("Enter a valid Volcengine Access Key ID.");

  const query = "Action=" + action + "&Version=" + version;
  const date = new Date(Date.now()).toISOString().replace(/[-:]/g, "").replace(/\.\d{3}Z$/, "Z");
  const day = date.slice(0, 8);
  const algorithm = "HMAC-SHA256";
  const hash = crypto.SHA256(body).toString();
  const scope = day + "/cn-north-1/" + product + "/request";
  const signed = "content-type;host;x-content-sha256;x-date";
  const headers = ["content-type:" + contentType, "host:" + host, "x-content-sha256:" + hash, "x-date:" + date, ""].join("\n");
  const canonical = ["POST", "/", query, headers, signed, hash].join("\n");
  const message = [algorithm, date, scope, crypto.SHA256(canonical).toString()].join("\n");
  const key = [day, "cn-north-1", product, "request"].reduce((previous, value) => crypto.HmacSHA256(value, previous), secret);
  const signature = crypto.HmacSHA256(message, key).toString();
  return $http.request({method: "POST", url: "https://" + host + "/?" + query, body, timeout: 25, cancelSignal,
    header: {
      "Content-Type": contentType,
      "X-Date": date,
      "X-Content-Sha256": hash,
      "Authorization": algorithm + " Credential=" + id + "/" + scope + ", SignedHeaders=" + signed + ", Signature=" + signature
    }
  });
}

function isAccessError(status, code) {
  return status === 401 || status === 403 ||
    (typeof code === "string" && /^(InvalidAccessKey|SignatureDoesNotMatch|AccessDenied|Unauthorized)/.test(code));
}

module.exports = {request, isAccessError};
