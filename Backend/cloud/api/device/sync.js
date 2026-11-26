import { getApi, handle } from '../../lib/http.js';
export default handle('POST', (req, body) => getApi().deviceSync(req.headers.authorization, body));
