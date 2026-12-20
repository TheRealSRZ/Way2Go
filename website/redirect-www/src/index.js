// Redirects every request to the same path and query on the apex domain.
export default {
  fetch(request) {
    const url = new URL(request.url);
    url.protocol = 'https:';
    url.hostname = 'way2go.fyi';
    url.port = '';
    return Response.redirect(url.toString(), 301);
  },
};
