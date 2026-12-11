/**
 * Returns a function that reads the workload's OIDC token from a file. Give
 * the function as the `oidcToken` option of `createVercelAppTokenProvider`,
 * for example for a Kubernetes projected service account token.
 *
 * The function reads the file again on each call, so a token that rotates on
 * disk stays current. If a read of the file does not finish, later calls wait
 * for that read instead of starting a new one.
 *
 * @param {string} filePath - The path of the file that holds the OIDC token.
 * @returns {() => Promise<string>} A function that resolves to the OIDC token in the file.
 * @throws {VercelAppTokenError} From the returned function, if the file is empty. File read errors are passed on as they are.
 *
 * @example
 *
 * ```js
 * const getVercelAppToken = createVercelAppTokenProvider({
 *   clientId: 'cl_abc123',
 *   teamId: 'team_xyz789',
 *   oidcToken: oidcTokenFromFile('/var/run/secrets/tokens/vercel'),
 * });
 * ```
 */
export declare function oidcTokenFromFile(filePath: string): () => Promise<string>;
