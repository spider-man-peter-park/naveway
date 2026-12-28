const service = require("./service");
const crypto = require("./crypto-js");
const codes = {"zh-Hans":"zh","zh-Hant":"cht",ja:"jp",ko:"kor",fr:"fra",es:"spa",ar:"ara",vi:"vie",id:"id",pt:"pt","pt-BR":"pot"};
exports.supportLanguages = () => [...service.languages, "pt-BR"];
exports.translate = async function(query, finish) {
  const appid = service.required("appID", "a Baidu translation App ID");
  const secret = service.required("secret", "a Baidu translation secret");
  const salt = String(Date.now()) + String(Math.random()).slice(2, 9);
  const body = {q: query.text, from: service.code(query.from, codes), to: service.code(query.to, codes),
                appid, salt, sign: crypto.MD5(appid + query.text + salt + secret).toString()};
  const response = await service.post("https://fanyi-api.baidu.com/api/trans/vip/translate",
    {"Content-Type": "application/x-www-form-urlencoded"}, body);
  if (response.error_code) throw Error("Baidu translation error " + response.error_code + ".");
  const items = response.trans_result || [];
  service.translated(finish, items.map(item => item.dst).join("\n"), service.nativeCode(response.from, codes), query.to);
};
