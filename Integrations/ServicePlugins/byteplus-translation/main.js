const chat = require("./chat-completion");
const provider = {
  buildBody: require("./model-prompt").chatBody,
  endpoint: "https://ark.ap-southeast.bytepluses.com/api/v3/chat/completions",
  keyLabel: "a BytePlus ModelArk API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*(?::[A-Za-z0-9][A-Za-z0-9._-]*)?$/
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
