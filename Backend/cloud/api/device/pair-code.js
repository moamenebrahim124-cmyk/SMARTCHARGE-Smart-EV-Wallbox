import { getApi, handle } from '../../lib/http.js';
export default handle('POST', (req, body) => getApi().devicePairCode(req.headers.authorization, body));
