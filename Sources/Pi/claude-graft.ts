// Claude Graft for Pi. It sends Pi's Anthropic requests through Graft's relay,
// so the accounts chosen on Graft's Pi page can answer them. Graft adds this
// file while Pi draws on another account and removes it when Pi stops. It acts
// only beside @gotgenes/pi-anthropic-auth, which shapes each request the way
// the service takes it from a subscription login.
import { connect } from "node:net";
import { createHmac, randomBytes } from "node:crypto";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const PORT = 47823;
const SOCKET = join(homedir(), "Library/Application Support/ClaudeGraft/pool/relay.sock");
type WindowsControl = { pipe: string; key: string };
const WINDOWS_CONTROL: WindowsControl | undefined = undefined;
const SERVICE = "https://api.anthropic.com";
const DOOR = `http://127.0.0.1:${PORT}/pi/`;
// Pi keeps a conversation on the service as a thread, sending only what is new,
// only at an address that names the service.
const NAMED = "/api.anthropic.com";
const SHAPER = "anthropic-auth:status";
// Shared by every copy of this module in the process: a /reload loads a new copy.
// One that rewrites the door's address differently takes a new name, so it goes in front.
const VALVE = Symbol.for("claude-graft.pi-valve.named");
const PROBE = Symbol.for("claude-graft.pi-probe");

type Shared = typeof globalThis & { [VALVE]?: true; [PROBE]?: Promise<boolean> };

/**
 * Whether Graft's relay is running and takes Pi's requests. It is asked on its
 * own socket, in a folder only this user can open, so a program that took the
 * port while the relay was gone is never sent Pi's login.
 */
function askRelay(): Promise<boolean> {
	return new Promise((resolve) => {
		let heard = "";
		const control = WINDOWS_CONTROL as WindowsControl | undefined;
		const challenge = control ? randomBytes(32).toString("hex") : undefined;
		const socket = connect(control?.pipe ?? SOCKET);
		const done = () => {
			socket.destroy();
			try {
				const reply = JSON.parse(heard);
				const proof = control && createHmac("sha256", Buffer.from(control.key, "hex")).update(challenge!).digest("hex");
				resolve(reply.pi === true && (!control || reply.piProof === proof));
			} catch {
				resolve(false);
			}
		};
		socket.setTimeout(2000, done);
		socket.on("error", done);
		socket.on("connect", () => socket.write(JSON.stringify({ piChallenge: challenge }) + "\n"));
		socket.on("data", (chunk) => {
			heard += chunk;
			if (heard.includes("\n") || heard.length > 2_000_000) done();
		});
		socket.on("end", done);
	});
}

/** Concurrent requests can share a probe that's still in flight. */
export async function relayTakesPi(): Promise<boolean> {
	const shared = globalThis as Shared;
	return shared[PROBE] ??= askRelay().finally(() => { delete shared[PROBE]; });
}

/** The service's own address for a request sent to the relay. */
export function direct(url: string): string {
	const path = url.slice(DOOR.length).replace(/^[^/]*/, "");
	return SERVICE + (path.startsWith(NAMED + "/") ? path.slice(NAMED.length) : path);
}

/**
 * A session keeps the address it started with, so a request from one that
 * outlived the relay goes straight to the service instead of failing.
 */
export function openValve(): void {
	const shared = globalThis as Shared;
	if (shared[VALVE]) return;
	const inner = globalThis.fetch;
	shared[VALVE] = true;
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const url = input instanceof Request ? input.url : String(input);
		if (url.startsWith(DOOR) && !(await relayTakesPi())) {
			input = input instanceof Request ? new Request(direct(url), input) : direct(url);
		}
		return inner(input, init);
	}) as typeof fetch;
}

export default function (pi: ExtensionAPI) {
	openValve();
	pi.on("session_start", async (_event, ctx) => {
		const now = (ctx.modelRegistry.getProvider("anthropic")?.baseUrl ?? "").replace(/\/+$/, "");
		const ours = now.startsWith(DOOR);
		// An address somebody set for Anthropic is theirs to keep.
		if (now !== SERVICE && !ours) return;
		const shaped = pi.getCommands().some((command) => command.name === SHAPER);
		if (shaped && (await relayTakesPi())) {
			// In the address rather than a header, which Pi would send to every
			// provider; the relay reads it and takes it off.
			pi.registerProvider("anthropic", { baseUrl: DOOR + ctx.sessionManager.getSessionId() + NAMED });
		} else if (ours) {
			pi.registerProvider("anthropic", { baseUrl: SERVICE });
		}
	});
}
