// Requests to the web interface of the music service.

const PROVIDER = "youtube-music";
const SOURCE = "YouTube Music";
const SITE = "https://music.youtube.com";
const WEB_CLIENT = {clientName: "WEB_REMIX", clientVersion: "1.20261216.01.00", number: "67"};
const WEB_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36";

const session = {region: "US", visitor: ""};

function initialize(settings) {
  const region = clean(at(settings, "region")).toUpperCase();
  session.region = /^[A-Z]{2}$/.test(region) ? region : "US";
}

function postMusic(endpoint, body, client) {
  const active = client || WEB_CLIENT;
  const context = {clientName: active.clientName, clientVersion: active.clientVersion, hl: "en", gl: session.region};
  // Later pages of the home feed are only found with the id of the first.
  if (session.visitor) context.visitorData = session.visitor;
  const response = send(SITE + "/youtubei/v1/" + endpoint + "?prettyPrint=false", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "User-Agent": active.agent || WEB_AGENT,
      "Origin": SITE,
      "Referer": SITE + "/",
      "X-YouTube-Client-Name": active.number,
      "X-YouTube-Client-Version": active.clientVersion
    },
    body: JSON.stringify(Object.assign({context: {client: context}}, body))
  });
  const answer = readJson(response, SOURCE);
  if (!session.visitor) session.visitor = clean(at(answer, "responseContext", "visitorData"));
  return answer;
}

function browse(id, params) {
  const body = {browseId: id};
  // Only the charts take the country apart from the client's own.
  if (id === "FEmusic_charts") body.formData = {selectedValues: [session.region]};
  if (params) body.params = params;
  return postMusic("browse", body);
}

function browseMore(token) { return postMusic("browse", {continuation: token}); }
