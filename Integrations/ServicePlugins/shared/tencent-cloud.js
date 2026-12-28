"use strict";

const service = require("./service");
const crypto = require("./crypto-js");

const contentType = "application/json; charset=utf-8";
const signedFields = "content-type;host;x-tc-action";
const algorithm = "TC3-HMAC-SHA256";

function credentials() {
  const id = service.required("key", "a Tencent Cloud SecretId");
  const key = service.required("secret", "a Tencent Cloud SecretKey");
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(id)) throw Error("Enter a valid Tencent Cloud SecretId.");
  return {id, key};
}

function signedHeaders(provider, host, body, credentials) {
  const {product, action, version} = provider;
  const {id, key} = credentials;
  const timestamp = Math.floor(Date.now() / 1000);
  const day = new Date(timestamp * 1000).toISOString().slice(0, 10);
  const scope = day + "/" + product + "/tc3_request";
  const canonicalHeaders = [
    "content-type:" + contentType,
    "host:" + host,
    "x-tc-action:" + action.toLowerCase()
  ].join("\n");
  const canonical = ["POST", "/", "", canonicalHeaders, "", signedFields, crypto.SHA256(body).toString()].join("\n");
  const stringToSign = [algorithm, timestamp, scope, crypto.SHA256(canonical).toString()].join("\n");
  const dateKey = crypto.HmacSHA256(day, "TC3" + key);
  const serviceKey = crypto.HmacSHA256(product, dateKey);
  const signingKey = crypto.HmacSHA256("tc3_request", serviceKey);
  const signature = crypto.HmacSHA256(stringToSign, signingKey).toString();
  return {
    "Content-Type": contentType,
    "X-TC-Action": action,
    "X-TC-Version": version,
    "X-TC-Timestamp": String(timestamp),
    "Authorization": algorithm + " Credential=" + id + "/" + scope +
      ", SignedHeaders=" + signedFields + ", Signature=" + signature
  };
}

function request(provider, body, credentials, cancelSignal) {
  const host = provider.product + ".tencentcloudapi.com";
  const header = signedHeaders(provider, host, body, credentials);
  if (provider.region) header["X-TC-Region"] = provider.region;
  if (credentials.token) header["X-TC-Token"] = credentials.token;
  return $http.request({
    method: "POST", url: "https://" + host + "/",
    header, body, timeout: provider.timeout ?? 25, cancelSignal
  });
}

module.exports = {credentials, request};
