"use strict";

const service = require("./service");
const aliases = {"zh-Hans": "zh"};
const targets = $info.navewayTranslationTargets;
const languages = Object.keys(targets);

exports.supportLanguages = () => languages;
exports.translate = async (query, finish) => {
  const token = service.required("key", "a Caiyun access token");
  if (!Object.hasOwn(targets, query.from) || !targets[query.from].includes(query.to)) {
    throw Error("Select a translation direction supported by Caiyun.");
  }
  const direction = service.code(query.from, aliases) + "2" + service.code(query.to, aliases);
  const nonce = crypto.getRandomValues(new Uint32Array(2));
  const reply = await $http.request({
    method: "POST", url: "https://api.interpreter.caiyunai.com/v1/translator", cancelSignal: query.cancelSignal,
    header: {"Content-Type": "application/json", "X-Authorization": "token " + token},
    body: {
      source: [query.text], trans_type: direction, detect: query.from === "auto", media: "text", replaced: true,
      request_id: Date.now().toString(36) + "-" + Array.from(nonce, value => value.toString(36)).join("-")
    }
  });
  const status = reply?.response?.statusCode;
  if (status === 401 || status === 403) throw Error("Caiyun denied the request. Check the access token.");
  if (status === 429) throw Error("The provider rate-limited the request. Try again later.");
  const target = reply?.data?.target;
  if (status !== 200 || !Array.isArray(target) || target.length !== 1) {
    throw Error("The provider did not complete the translation.");
  }
  service.translated(finish, target[0], query.from, query.to);
};
