"use strict";

const chat = require("./chat-completion");
const names = {
  "zh-Hans": "简体中文", en: "英语", ja: "日语", ko: "韩语", fr: "法语", de: "德语", es: "西班牙语", it: "意大利语",
  pt: "葡萄牙语", ru: "俄语", ar: "阿拉伯语", nl: "荷兰语", pl: "波兰语", ro: "罗马尼亚语", sv: "瑞典语",
  tr: "土耳其语", hi: "印地语", vi: "越南语", th: "泰语", id: "印度尼西亚语", ms: "马来语", fil: "菲律宾语",
  uk: "乌克兰语", fa: "波斯语", cs: "捷克语", el: "希腊语", da: "丹麦语", hu: "匈牙利语", fi: "芬兰语",
  nb: "书面挪威语", sk: "斯洛伐克语", bg: "保加利亚语"
};
const provider = {
  endpoint: "https://index-translate.bilibili.com/v1/chat/completions",
  apiKey: () => "",
  modelPattern: /^Index-Translate-(?:2B|9B|35B-A3B)$/,
  format: "plain",
  showReasoning: false,
  buildBody(query, model, stream) {
    const origin = query.from === "auto" ? "" : names[query.from];
    const destination = names[query.to];
    if (!Object.hasOwn(names, query.to) || (query.from !== "auto" && !Object.hasOwn(names, query.from))) {
      throw Error("Select languages supported by bilibili Index-Translate.");
    }
    const prompt = "把下面的" + origin + "文本译成" + destination + "。保留段落，只输出译文。\n\n";
    return {
      model, stream, chat_template_kwargs: {enable_thinking: false},
      messages: [{role: "user", content: prompt + query.text}]
    };
  }
};

exports.supportLanguages = () => ["auto", ...Object.keys(names)];
exports.translate = (query, finish) => chat.translate(provider, query, finish);
