const UPSTREAM = "https://mirzaarsyad74-cmyk.github.io/patchwiki";

export default {
  async fetch(request) {
    const url = new URL(request.url);
    const targetUrl = UPSTREAM + url.pathname + url.search;

    const upstreamReq = new Request(targetUrl, {
      method: request.method,
      headers: request.headers,
      redirect: "follow",
    });

    const response = await fetch(upstreamReq);
    const newHeaders = new Headers(response.headers);
    newHeaders.set("Access-Control-Allow-Origin", "*");

    return new Response(response.body, {
      status: response.status,
      statusText: response.statusText,
      headers: newHeaders,
    });
  },
};
