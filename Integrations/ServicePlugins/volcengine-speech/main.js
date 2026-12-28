"use strict";

const service = require("./service");
const crypto = require("./crypto-js");
const languages = {en: "en", "en-US": "en", "en-GB": "en", "zh-Hans": "", "zh-Hant": "", ja: "ja", id: "id", es: "es-es",
  "es-ES": "es-es", "es-MX": "es-mx", fr: "fr", de: "de", nl: "nl", nb: "no", uk: "uk", fi: "fi", da: "da", cs: "cs",
  hu: "hu", el: "el", ro: "ro", hi: "hi", ko: "ko", "pt-BR": "pt-br"};
const resources = ["seed-tts-2.0", "seed-tts-1.0", "seed-tts-1.0-concurr"];
const complete = 20000000;
const invalidStream = "Volcengine Speech returned an invalid audio stream.";

function authentication() {
  const key = String($option.key || "").trim();
  if (key) return {"X-Api-Key": key};
  const appID = String($option.appID || "").trim();
  const token = String($option.accessToken || "").trim();
  if (!/^\d{1,32}$/.test(appID) || !token) {
    throw Error("Enter a Volcengine Speech API key or the legacy App ID and Access Token.");
  }
  return {"X-Api-App-Id": appID, "X-Api-Access-Key": token};
}

function checkResponse(status, code) {
  if (status === 401 || status === 403 || code === 45000000) {
    throw Error("Volcengine denied the speech request. Check the credentials and voice permissions.");
  }
  if (status === 429) throw Error("Volcengine rate-limited the speech request.");
  if (code === 40402003) throw Error("Volcengine Speech rejected the text length.");
  if (!(status >= 200 && status < 300) || (code !== undefined && code !== 0 && code !== complete)) {
    throw Error("Volcengine could not synthesize the text.");
  }
}

exports.supportLanguages = () => Object.keys(languages);
exports.tts = async function(query, finish) {
  const auth = authentication();
  const resource = String($option.resource || "seed-tts-2.0").trim();
  if (!resources.includes(resource)) throw Error("Choose a supported Volcengine Speech resource.");
  const defaultVoice = resource === "seed-tts-2.0" ? "zh_female_vv_uranus_bigtts" : "";
  const speaker = String($option.voice || "").trim() || defaultVoice;
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(speaker)) throw Error("Enter a voice ID for the selected Volcengine Speech resource.");
  if (typeof query.text !== "string" || !query.text.trim()) throw Error("Enter text for Volcengine Speech.");
  const params = {text: query.text, speaker, audio_params: {format: "mp3", sample_rate: 24000}};
  if (Object.hasOwn(languages, query.lang) && languages[query.lang]) {
    params.additions = JSON.stringify({explicit_language: languages[query.lang]});
  }

  const audio = crypto.lib.WordArray.create();
  let ended = false;
  const consume = service.sseMessages(message => {
    let frame;
    try { frame = JSON.parse(message); }
    catch { throw Error(invalidStream); }
    if (!Number.isInteger(frame?.code) || ended) throw Error(invalidStream);
    checkResponse(200, frame.code);
    if (frame.data != null && frame.data !== "") {
      if (typeof frame.data !== "string" || frame.data.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(frame.data)) {
        throw Error(invalidStream);
      }
      audio.concat(crypto.enc.Base64.parse(frame.data));
    }
    ended = frame.code === complete;
  });
  const reply = await $http.streamRequest({method: "POST", url: "https://openspeech.bytedance.com/api/v3/tts/unidirectional/sse",
    header: {...auth, "X-Api-Resource-Id": resource, "Content-Type": "application/json", "Accept": "text/event-stream"},
    body: {req_params: params}, timeout: 45, cancelSignal: query.cancelSignal, streamHandler: consume});
  checkResponse(reply?.response?.statusCode);
  if (!ended || reply?.response?.MIMEType !== "text/event-stream") throw Error(invalidStream);
  const first = audio.words[0] >>> 0;
  const mp3 = (first >>> 8) === 0x494433 || ((first >>> 21) === 0x7ff && ((first >>> 17) & 3) === 1);
  if (audio.sigBytes < 4 || !mp3) throw Error("Volcengine Speech returned no MP3 audio.");
  finish({result: {type: "base64", value: audio.toString(crypto.enc.Base64)}});
};
