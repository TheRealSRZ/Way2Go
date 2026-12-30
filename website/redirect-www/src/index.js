// Redirects every request to the same path and query on the apex domain. The extra header makes
// browsers use https for www from then on (they ignore it on a plain http answer).
export default {
  fetch(request) {
    const url = new URL(request.url);
    url.protocol = 'https:';
    url.hostname = 'way2go.fyi';
    url.port = '';
    return new Response(null, {
      status: 301,
      headers: {
        Location: url.toString(),
        'Strict-Transport-Security': 'max-age=31536000',
      },
    });
  },
};
