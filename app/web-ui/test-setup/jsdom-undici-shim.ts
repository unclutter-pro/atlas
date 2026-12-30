/**
 * Bun's built-in `undici` replacement only implements the `redirect`,
 * `retry` and `dump` interceptors. jsdom >=31 also needs `decompress`
 * (lib/api.js reads it at import time to build its resource loader's
 * default dispatcher). These DOM tests never issue a real network request
 * through jsdom's resource loader, so a passthrough interceptor satisfies
 * the import without pulling in real decompression.
 */
import { interceptors } from "undici";

const anyInterceptors = interceptors as Record<string, unknown>;
if (typeof anyInterceptors.decompress !== "function") {
  anyInterceptors.decompress = () => (dispatch: unknown) => dispatch;
}
