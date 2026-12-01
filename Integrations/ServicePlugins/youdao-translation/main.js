const service = require("./service");
const crypto = require("./crypto-js");
const codes = {"zh-Hans":"zh-CHS","zh-Hant":"zh-CHT"};
exports.supportLanguages = () => service.languages;
exports.translate = async function(query, finish) {
  const appKey = service.required("appID", "a Youdao application ID");
  const secret = service.required("secret", "a Youdao application secret");
  const points = Array.from(query.text);
  const input = points.length <= 20 ? query.text : points.slice(0,10).join("") + points.length + points.slice(-10).join("");
  const curtime = String(Math.floor(Date.now()/1000));
  const salt = String(Date.now()) + String(Math.random()).slice(2,9);
  const sign = crypto.SHA256(appKey + input + salt + curtime + secret).toString();
  const response = await service.post("https://openapi.youdao.com/api", {"Content-Type":"application/x-www-form-urlencoded"},
    {q:query.text, from:service.code(query.from,codes), to:service.code(query.to,codes), signType:"v3", appKey, salt, curtime, sign});
  if (String(response.errorCode) !== "0") throw Error("Youdao translation error " + String(response.errorCode || "unknown") + ".");
  const direction = String(response.l || "").split("2");
  service.translated(finish, (response.translation || []).join("\n"), service.nativeCode(direction[0] || query.from,codes), query.to);
};
