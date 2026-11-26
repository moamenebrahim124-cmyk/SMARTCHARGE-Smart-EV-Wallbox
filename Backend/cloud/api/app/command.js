import { getApi, handle } from '../../lib/http.js';
// POST: queue a command for the paired wallbox. GET ?id=…: its status/acknowledgement.
const post = handle('POST', (req, body) => getApi().appCommand(req.headers.authorization, body));
const get = handle('GET', (req) => getApi().appCommandStatus(req.headers.authorization, String(req.query?.id || '')));
export default (req, res) => (req.method === 'GET' ? get(req, res) : post(req, res));
