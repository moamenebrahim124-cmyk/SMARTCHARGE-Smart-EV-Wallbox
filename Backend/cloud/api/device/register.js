import { getApi, handle } from '../../lib/http.js';
export default handle('POST', (req, body) => getApi().registerDevice(req.headers['x-registration-key'], body));
