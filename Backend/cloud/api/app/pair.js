import { clientIp, getApi, handle } from '../../lib/http.js';
export default handle('POST', (req, body) => getApi().appPair(clientIp(req), body));
