const service = require("./service");
const voices = {en:"en-US","zh-Hans":"cmn-CN","zh-Hant":"cmn-TW",fr:"fr-FR",de:"de-DE",ja:"ja-JP",ko:"ko-KR",es:"es-ES",it:"it-IT",pt:"pt-BR",ru:"ru-RU",ar:"ar-XA",nl:"nl-NL",pl:"pl-PL",th:"th-TH",vi:"vi-VN",id:"id-ID"};
exports.supportLanguages = () => Object.keys(voices);
exports.tts = async function(query, finish) {
  const key = service.required("key", "a Google Cloud Text-to-Speech API key");
  const language = voices[query.lang];
  if (!language) throw Error("Choose a supported speech language.");
  const response = await service.post("https://texttospeech.googleapis.com/v1/text:synthesize",
    {"X-Goog-Api-Key":key, "Content-Type":"application/json"},
    {input:{text:query.text},voice:{languageCode:language},audioConfig:{audioEncoding:"MP3"}});
  if (!response.audioContent) throw Error("Google returned no audio.");
  finish({result:{type:"base64",value:response.audioContent}});
};
