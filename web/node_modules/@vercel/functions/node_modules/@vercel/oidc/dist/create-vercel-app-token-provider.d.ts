/**
 * Options for the `createVercelAppTokenProvider` function.
 *
 * Give exactly one of `oidcToken` and `clientSecret`. The provider reads the
 * OIDC token again each time it gets a new Vercel App token. For an OIDC token
 * that rotates, give a function, for example `oidcTokenFromFile`: a string is
 * sent unchanged, so the swap fails once that token expires.
 */
export interface VercelAppTokenProviderOptions {
    /** The client ID (`cl_*`) of the Vercel App. */
    clientId: string;
    /**
     * The team ID (`team_*`, not a slug) that the Vercel App token is limited
     * to. The Vercel App must be installed on this team.
     *
     * If you leave it out, the provider uses the `owner_id` claim of a Vercel
     * OIDC token (`https://oidc.vercel.com`), which is the ID of the team that
     * owns the project.
     *
     * Without a team ID, the token endpoint limits the token to the owning team
     * of a Vercel App that can only be installed on its owning team. For other
     * Vercel Apps, the token is not limited to one team, so each Vercel API
     * request must name its team (the `teamId` query parameter).
     */
    teamId?: string;
    /**
     * The workload's OIDC token (a JWT), or a function that returns it. For a
     * token in a file, use `oidcTokenFromFile`. The Vercel App must trust the
     * issuer of the token.
     */
    oidcToken?: string | (() => string | Promise<string>);
    /**
     * The client secret of the Vercel App. The provider sends it in the request
     * body (the `client_secret_post` client authentication method). Use it only
     * in server code: code that runs in a browser shows the secret to its users.
     */
    clientSecret?: string;
    /**
     * Get a new Vercel App token when the cached token expires within this time,
     * in milliseconds. The buffer is limited to half of the token's lifetime. In
     * the first half of the buffer, the new token is fetched in the background.
     * In the second half, calls wait for it, but for at most half of the time
     * that the cached token has left. Then they get the cached token.
     * @default 60000
     */
    expirationBufferMs?: number;
}
/**
 * Creates a function that returns a Vercel App token, for example for a
 * workload that runs outside Vercel, such as on a Kubernetes cluster.
 *
 * The function gets the token from the Vercel token endpoint
 * (`https://api.vercel.com/login/oauth/token`) with the `client_credentials`
 * grant, which the Vercel App must allow. It authenticates the Vercel App with
 * the workload's OIDC token (`oidcToken`) or with the client secret of the
 * Vercel App (`clientSecret`). For an OIDC token, the Vercel App must trust the
 * issuer of the token and allow the OIDC token client authentication method
 * (`oidc_token`). Set the audience (`aud`) of the OIDC token to
 * `https://api.vercel.com/login/oauth/token`, unless the trust rule of the
 * Vercel App requires another audience. The Vercel App token is
 * cached in memory and replaced shortly before it expires (see
 * `expirationBufferMs`). In the first half of that time, the replacement runs
 * in the background, and calls return the cached token at once. In the second
 * half, calls wait for the new token, but for at most half of the time that
 * the cached token has left. Then they get the cached token, and the
 * replacement continues. If the replacement fails, calls get the cached token
 * until it expires. Calls that run at the same time share one
 * refresh. The OIDC token read and the token request of a refresh must finish
 * within 30 seconds together. After a failed refresh, no new request is sent
 * for a time. The base time is 5 seconds, and each further failure doubles it,
 * up to 30 seconds. A random factor from 0.5 to 1.5 multiplies the base time,
 * to spread the requests of many workloads. So the first wait is 2.5 to 7.5
 * seconds, and the longest wait is 45 seconds. A longer `Retry-After` time of
 * the token endpoint replaces the wait, up to 5 minutes.
 *
 * @param {VercelAppTokenProviderOptions} options - The options for the provider.
 * @returns {() => Promise<string>} A function that resolves to a Vercel App token.
 * @throws {VercelAppTokenError} From the returned function, if the token endpoint returns an error or the OIDC token is empty. Network errors, timeouts, and errors of the `oidcToken` function, such as file read errors, are passed on as they are.
 *
 * @example
 *
 * ```js
 * const getVercelAppToken = createVercelAppTokenProvider({
 *   clientId: 'cl_abc123',
 *   teamId: 'team_xyz789',
 *   oidcToken: oidcTokenFromFile('/var/run/secrets/tokens/vercel'),
 * });
 *
 * const token = await getVercelAppToken();
 * ```
 */
export declare function createVercelAppTokenProvider(options: VercelAppTokenProviderOptions): () => Promise<string>;
/**
 * Returns a function that builds the auth headers for a Vercel API request
 * with a Vercel App token, for the `getAuthHeaders` option of SDKs such as
 * `@vercel/connect`. The function gets, caches and renews the token in the
 * same way as the function of {@link createVercelAppTokenProvider}.
 *
 * A Vercel App token is a Bearer token, so the function returns an
 * `authorization` header only. The function takes the method and the URL of
 * the request, which a DPoP proof (RFC 9449) is signed for. So if Vercel App
 * tokens become DPoP-bound, the function can add the proof, and its callers
 * do not change.
 *
 * @param {VercelAppTokenProviderOptions} options - The options for the provider.
 * @returns {(method: string, url: string) => Promise<Record<string, string>>} A function that resolves to the auth headers for one request.
 * @throws {VercelAppTokenError} From the returned function, in the same cases as the function of {@link createVercelAppTokenProvider}.
 *
 * @example
 *
 * ```js
 * const getAuthHeaders = createVercelAppAuthHeaders({
 *   clientId: 'cl_abc123',
 *   teamId: 'team_xyz789',
 *   oidcToken: oidcTokenFromFile('/var/run/secrets/tokens/vercel'),
 * });
 *
 * const headers = await getAuthHeaders('GET', 'https://api.vercel.com/v2/user');
 * ```
 */
export declare function createVercelAppAuthHeaders(options: VercelAppTokenProviderOptions): (method: string, url: string) => Promise<Record<string, string>>;
