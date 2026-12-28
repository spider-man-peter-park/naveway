const mt = require("./qwen-mt");
const provider = {
  endpoint: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions",
  keyLabel: "a Singapore Model Studio API key"
};

exports.supportLanguages = mt.supportLanguages;
exports.translate = (query, finish) => mt.translate(provider, query, finish);
