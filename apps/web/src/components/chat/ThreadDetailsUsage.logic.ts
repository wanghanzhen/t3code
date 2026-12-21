import { keptProviderTurns } from "@t3tools/client-runtime/state/context-window";
import type { ThreadStructure } from "@t3tools/client-runtime/state/models";
import { EnvironmentId } from "@t3tools/contracts/baseSchemas";
import type { ProviderInstanceId } from "@t3tools/contracts/providerInstance";
import type {
  ServerProviderUsageLimits,
  UsageLimitSourceSnapshots,
} from "@t3tools/contracts/providerUsageLimits";
import type { ServerProvider } from "@t3tools/contracts/server";
import {
  collectLimitAccounts,
  collectLimitPools,
  collectProviderUsageLimits,
  displayLimitWindows,
  hubRoutes,
  instanceHubs,
  sortUsageWindows,
  type LimitPoolWindow,
} from "@t3tools/shared/usageLimits";
import { limitsNotice } from "@t3tools/shared/usageLimitsCopy";
import * as DateTime from "effect/DateTime";

export type ThreadDetailsLimits =
  | { readonly kind: "instance"; readonly limits: ServerProviderUsageLimits }
  | { readonly kind: "pool"; readonly windows: readonly LimitPoolWindow[] };

export interface ThreadTurnStats {
  readonly tokensPerSecond: number | null;
  readonly outputTokens: number | null;
  readonly durationMs: number | null;
  readonly cacheHitRate: number | null;
  readonly inputTokens: number | null;
  readonly cachedInputTokens: number | null;
}

export interface ThreadCacheStats {
  readonly hitRate: number | null;
  readonly inputTokens: number | null;
  readonly cachedInputTokens: number | null;
}

/**
 * 累加 reasoning 和 assistant_message 的流式输出耗时：即该 turn 的解码时间，不含工具等待和 TTFT。
 * outputTokens 包含 reasoning，所以 reasoning 的耗时也计入分母。
 */
function assistantDecodeDurationMs(
  turnId: string,
  items: ThreadStructure["turnItems"],
): number | null {
  let total = 0;
  for (const item of items) {
    if (
      (item.type !== "assistant_message" && item.type !== "reasoning") ||
      item.providerTurnId !== turnId
    ) {
      continue;
    }
    if (item.startedAt === null || item.completedAt === null) continue;
    const duration =
      DateTime.toEpochMillis(item.completedAt) - DateTime.toEpochMillis(item.startedAt);
    if (duration > 0) total += duration;
  }
  return total > 0 ? total : null;
}

function contextCacheHitRate(usage: {
  readonly inputTokens?: number | null | undefined;
  readonly cachedInputTokens?: number | null | undefined;
}): number | null {
  const inputTokens = usage.inputTokens ?? null;
  const cachedInputTokens = usage.cachedInputTokens ?? null;
  if (inputTokens === null || cachedInputTokens === null || inputTokens <= 0) return null;
  return Math.min(1, Math.max(0, cachedInputTokens / inputTokens));
}

/** 跳过未完成的轮次，避免流式中的半截数据拉低或抬高统计。 */
export function latestProviderTurnStats(
  projection: Pick<ThreadStructure, "providerTurns" | "runs" | "attempts" | "turnItems"> | null,
  activeProviderThreadId: string | null | undefined,
): ThreadTurnStats | null {
  if (projection === null) return null;
  const turns = keptProviderTurns(projection)
    .filter(
      (turn) => activeProviderThreadId == null || turn.providerThreadId === activeProviderThreadId,
    )
    .sort((left, right) => right.ordinal - left.ordinal);
  for (const turn of turns) {
    if (turn.completedAt === null) continue;
    const outputTokens = turn.turnTokenUsage?.outputTokens ?? turn.tokenUsage?.outputTokens ?? null;
    const durationMs = assistantDecodeDurationMs(turn.id, projection.turnItems);
    const tokensPerSecond =
      outputTokens !== null && outputTokens > 0 && durationMs !== null
        ? outputTokens / (durationMs / 1000)
        : null;
    const cacheUsage = [turn.turnTokenUsage, turn.tokenUsage].find(
      (usage) => contextCacheHitRate(usage ?? {}) !== null,
    );
    const cacheHitRate = cacheUsage ? contextCacheHitRate(cacheUsage) : null;
    if (tokensPerSecond !== null || cacheHitRate !== null) {
      return {
        tokensPerSecond,
        outputTokens,
        durationMs,
        cacheHitRate,
        inputTokens: cacheUsage?.inputTokens ?? null,
        cachedInputTokens: cacheUsage?.cachedInputTokens ?? null,
      };
    }
  }
  return null;
}

export function selectLatestProviderTurnStats(
  structure: ThreadStructure | null,
): ThreadTurnStats | null {
  if (structure === null) return null;
  const activeProviderThread = structure.providerThreads.find(
    (thread) => thread.id === structure.thread.activeProviderThreadId,
  );
  return latestProviderTurnStats(structure, activeProviderThread?.id ?? null);
}

/** 优先使用最近一个 turn 的缓存统计，缺失时回退到上下文窗口快照。 */
export function resolveThreadCacheStats(
  turnStats: Pick<ThreadTurnStats, "cacheHitRate" | "inputTokens" | "cachedInputTokens"> | null,
  usage: {
    readonly inputTokens?: number | null | undefined;
    readonly cachedInputTokens?: number | null | undefined;
  },
): ThreadCacheStats {
  if (turnStats?.cacheHitRate != null) {
    return {
      hitRate: turnStats.cacheHitRate,
      inputTokens: turnStats.inputTokens,
      cachedInputTokens: turnStats.cachedInputTokens,
    };
  }
  return {
    hitRate: contextCacheHitRate(usage),
    inputTokens: usage.inputTokens ?? null,
    cachedInputTokens: usage.cachedInputTokens ?? null,
  };
}

/** 缓存命中率向下取整到 1 位小数，避免部分命中被四舍五入成 100%。 */
export function formatCacheHitRate(cacheHitRate: number, locale?: string): string {
  const clamped = Math.max(0, Math.min(1, cacheHitRate));
  const floored = Math.floor(clamped * 1000) / 1000;
  return new Intl.NumberFormat(locale, {
    style: "percent",
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  }).format(floored);
}

/** 10 以上取整；10 以下保留 1 位小数。 */
export function formatTokensPerSecond(tokensPerSecond: number): string {
  const clamped = Math.max(0, tokensPerSecond);
  return clamped >= 10 ? String(Math.round(clamped)) : String(Math.round(clamped * 10) / 10);
}

// collectLimitAccounts keys its input by environment; the card reads one, so any id serves.
const CARD_ENVIRONMENT = EnvironmentId.make("thread-details");

export function resolveThreadDetailsLimits(
  providerInstanceId: ProviderInstanceId | null,
  model: string | null,
  providers: readonly ServerProvider[],
  sources: UsageLimitSourceSnapshots,
  now: number,
): ThreadDetailsLimits | null {
  const provider = providers.find((entry) => entry.instanceId === providerInstanceId);
  if (!provider) return null;
  const report = collectProviderUsageLimits(provider.instanceId, providers, sources, now, model);
  // Only this instance's data: the report keeps one instance per login, and any other entry may be
  // a different login or workspace, so fall back to the instance's own snapshot.
  const fallbackOwn = provider.usageLimits;
  const fallbackWindows = fallbackOwn
    ? sortUsageWindows(provider.driver, fallbackOwn.windows)
    : undefined;
  const own =
    report?.accounts.find((entry) => entry.instanceId === provider.instanceId)?.limits ??
    (fallbackOwn && fallbackWindows !== fallbackOwn.windows
      ? { ...fallbackOwn, windows: fallbackWindows! }
      : fallbackOwn);
  if (!own) return null;
  const hubs = instanceHubs(provider, sources);
  if (limitsNotice(own) === null || hubs.length === 0) return { kind: "instance", limits: own };
  // An instance sent to a hub reads no limits of its own; its hub pools the accounts it spends.
  return hubPool(provider.driver, model, providers, hubs, now) ?? { kind: "instance", limits: own };
}

export function resolveThreadHttpQuotas(
  providerInstanceId: ProviderInstanceId | null,
  sources: UsageLimitSourceSnapshots,
) {
  if (providerInstanceId === null) return [];
  return sources.flatMap((source) =>
    source.kind === "http"
      ? (source.quotaAccounts ?? []).flatMap((account) =>
          account.providerInstanceId === providerInstanceId
            ? account.windows.map((window) => ({
                key: JSON.stringify([source.id, account.id, window.id]),
                accountLabel: account.label,
                window,
              }))
            : [],
        )
      : [],
  );
}

export function nextPoolReset(window: LimitPoolWindow, now: number) {
  const pooled = window.members.length > 1;
  return (
    window.resets.find((reset) => reset.at > now && (!pooled || reset.restoresPercent > 0)) ?? null
  );
}

function hubPool(
  driver: ServerProvider["driver"],
  model: string | null,
  providers: readonly ServerProvider[],
  sources: UsageLimitSourceSnapshots,
  now: number,
): ThreadDetailsLimits | null {
  const routes = hubRoutes(sources, driver, model);
  const routed = sources.map((source) => ({
    ...source,
    accounts: source.accounts.filter(routes),
  }));
  const readable = routed
    .flatMap((source) => source.accounts)
    .filter((account) => limitsNotice(account.usageLimits) === null);
  if (readable.length === 0) return null;
  // A signed-in login joins the pool only as a fresher reading of an account the hub routes to.
  const signedIn = providers.filter((provider) =>
    readable.some(
      (account) =>
        account.driver === provider.driver &&
        account.workspaceId === provider.auth.workspaceId &&
        account.email !== undefined &&
        account.email.toLowerCase() === provider.auth.email?.toLowerCase(),
    ),
  );
  const presentations = new Map([
    [
      CARD_ENVIRONMENT,
      {
        entry: { target: { label: "" } },
        serverConfig: { providers: signedIn, usageLimitSources: routed },
      },
    ],
  ]);
  const pools = collectLimitPools(collectLimitAccounts(presentations), now);
  return pools.length > 0 ? { kind: "pool", windows: pools.flatMap(displayLimitWindows) } : null;
}

export function poolSources(window: Pick<LimitPoolWindow, "members">) {
  const hubs = window.members.flatMap(({ account }) =>
    account.environments.length === 0 && account.sourceLabel ? [account.sourceLabel] : [],
  );
  const signedIn = window.members.some(({ account }) => account.environments.length > 0);
  return { hubs: [...new Set(hubs)], signedIn };
}
