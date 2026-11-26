import { getApi, handle } from '../../lib/http.js';
export default handle('GET', (req) => getApi().appState(req.headers.authorization));
