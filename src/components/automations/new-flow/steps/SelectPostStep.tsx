import { motion } from "motion/react";
import { ChatCircle, PlayCircle, Stack, MagnifyingGlass, InstagramLogo, FacebookLogo, Heart } from "@/components/phosphor";
import { cn, truncateWithEllipsis } from "@/lib/utils";
import { PillToggle } from "@/components/ui/PillToggle";
import { useState, type FormEvent } from "react";
import { useInstagramPosts, useResolveInstagramPost } from "@/hooks/useInstagramPosts";
import { useFacebookPosts, useResolveFacebookPost } from "@/hooks/useFacebookPosts";
import { shouldShowLoadMore } from "./postPickerUtils";
import { PostThumb } from "@/components/automations/PostThumb";

interface SelectPostStepProps {
    onSelect: (postId: string, name: string, thumbnailUrl?: string | null, caption?: string) => void;
    selectedPost: string | null;
    flowName: string;
    instagramAccountId?: string | null;
    /** Facebook Page automations (2026-11-19): when channel is
     *  'facebook' the picker lists the Page's posts instead. */
    channel?: "instagram" | "facebook";
    facebookPageId?: string | null;
    /** Hide "Trigger on all posts" — reel_dm funnels always target one
        specific reel (one automation per reel), so "all" is not offered. */
    allowAllPosts?: boolean;
    /** Which filter the picker opens on (reel_dm opens on Reels). */
    initialFilter?: "all" | "reels" | "posts";
}

export function SelectPostStep({ onSelect, selectedPost, flowName, instagramAccountId, channel = "instagram", facebookPageId, allowAllPosts = true, initialFilter = "all" }: SelectPostStepProps) {
    const [searchQuery, setSearchQuery] = useState("");
    const [filter, setFilter] = useState<"all" | "reels" | "posts">(initialFilter);
    const isFacebook = channel === "facebook";
    // Both hooks run unconditionally (hooks rules); only the active
    // channel's query is enabled (the other gets an undefined id).
    const igPosts = useInstagramPosts(isFacebook ? undefined : instagramAccountId);
    const fbPosts = useFacebookPosts(isFacebook ? facebookPageId : undefined);
    const { data, isLoading, isError, fetchNextPage, hasNextPage, isFetchingNextPage, isFetching, refresh } = isFacebook ? fbPosts : igPosts;
    const resolveIgPost = useResolveInstagramPost();
    const resolveFbPost = useResolveFacebookPost();
    const [pasteUrl, setPasteUrl] = useState("");
    const [pasteError, setPasteError] = useState<string | null>(null);
    const [pasteLoading, setPasteLoading] = useState(false);

    const allPosts = data?.pages.flatMap(p => p.posts) ?? [];

    // Paste-link: the list only ever shows posts the connected account
    // OWNS (collab posts owned by the other account never appear), so
    // a pasted link resolves the post by ID and selects it through the
    // exact same onSelect path as clicking a tile.
    async function handlePasteSubmit(e: FormEvent) {
        e.preventDefault();
        if (pasteLoading) return;
        if (isFacebook) {
            if (!facebookPageId) return;
        } else if (!instagramAccountId) {
            return;
        }
        const url = pasteUrl.trim();
        if (!url) return;
        setPasteLoading(true);
        setPasteError(null);
        try {
            const post = isFacebook
                ? await resolveFbPost(facebookPageId!, url)
                : await resolveIgPost(instagramAccountId!, url);
            onSelect(post.id, flowName, post.thumbnail_url ?? post.media_url ?? null, post.caption ?? "");
        } catch (err) {
            setPasteError(err instanceof Error ? err.message : "Could not load this post — check the link.");
        } finally {
            setPasteLoading(false);
        }
    }

    const filteredPosts = allPosts.filter(post => {
        const matchesSearch = post.caption.toLowerCase().includes(searchQuery.toLowerCase());
        const matchesFilter =
            filter === "all" ||
            (filter === "reels" && post.type === "reel") ||
            (filter === "posts" && post.type !== "reel");
        return matchesSearch && matchesFilter;
    });

    const hasMore = shouldShowLoadMore(hasNextPage);

    // Flex root (2026-12-01, post-picker scroll fix): `flex-1 min-h-0`
    // (not `h-full`) so the step's height comes from the modal's flex
    // chain, never from a percentage resolving through a flex item —
    // the chain Safari failed to resolve, which left this grid at
    // content height and unscrollable. The grid below is `flex-auto
    // min-h-0 overflow-y-auto`, so it now gets a constrained height
    // and scrolls, and the "Load more" button under it is reachable.
    return (
        <div className="flex flex-col w-full flex-1 min-h-0">
            {/* Top bar */}
            <div className="sticky top-0 z-20 bg-background border-b border-border">
                <div className="px-5 py-3 flex flex-col sm:flex-row sm:items-center justify-between gap-3">
                    <div className="flex items-center gap-2.5">
                        {/* Facebook's /posts edge exposes no media type, so
                            every post maps to 'image' — no Reels/Photos
                            split for Facebook. */}
                        {!isFacebook && (
                            <PillToggle
                                size="sm"
                                value={filter}
                                onChange={setFilter}
                                capitalize
                                ariaLabel="Media filter"
                                options={[
                                    { value: "all", label: "All media" },
                                    { value: "reels", label: "Reels" },
                                    { value: "posts", label: "Photos" },
                                ]}
                            />
                        )}
                        {allowAllPosts && (
                            <button
                                onClick={() => onSelect("all", flowName, null, "")}
                                className="inline-flex items-center gap-1.5 h-8 px-3 text-[12px] font-medium border border-border hover:border-foreground/25 rounded-lg transition-colors"
                            >
                                <Stack className="w-3.5 h-3.5 opacity-60" />
                                Trigger on all posts
                            </button>
                        )}
                        <button
                            type="button"
                            onClick={refresh}
                            disabled={isFetching}
                            title={isFacebook ? "Reload posts from Facebook (skips the 5-minute cache)" : "Reload posts from Instagram (skips the 5-minute cache)"}
                            className="inline-flex items-center gap-1.5 h-8 px-3 text-[12px] font-medium border border-border hover:border-foreground/25 rounded-lg transition-colors disabled:opacity-60"
                        >
                            {isFetching ? "Refreshing…" : "Refresh"}
                        </button>
                    </div>

                    <div className="relative w-full sm:w-60">
                        <MagnifyingGlass className="absolute left-3 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-muted-foreground" />
                        <input
                            type="text"
                            placeholder="Search captions…"
                            value={searchQuery}
                            onChange={(e) => setSearchQuery(e.target.value)}
                            className="w-full h-8 bg-muted/50 border border-border rounded-lg pl-8 pr-3 text-[13px] outline-none focus:border-foreground/30 transition-colors"
                        />
                    </div>
                </div>
            </div>

            {/* Grid */}
            <div className="flex-auto min-h-0 overflow-y-auto p-5 custom-scrollbar">
                <div className="max-w-5xl mx-auto">
                    {!instagramAccountId && !isFacebook ? (
                        <div className="flex flex-col items-center justify-center p-12 text-center border border-border border-dashed rounded-xl">
                            <InstagramLogo className="w-7 h-7 text-muted-foreground/30 mb-3" />
                            <p className="text-[13px] text-muted-foreground font-medium">No Instagram account connected.</p>
                            <p className="text-[12px] text-muted-foreground/70 mt-1">
                                Connect your account in Settings first.
                            </p>
                        </div>
                    ) : isFacebook && !facebookPageId ? (
                        <div className="flex flex-col items-center justify-center p-12 text-center border border-border border-dashed rounded-xl">
                            <FacebookLogo className="w-7 h-7 text-muted-foreground/30 mb-3" />
                            <p className="text-[13px] text-muted-foreground font-medium">No Facebook Page connected.</p>
                            <p className="text-[12px] text-muted-foreground/70 mt-1">
                                Connect your Page in Settings first.
                            </p>
                        </div>
                    ) : isLoading ? (
                        <div className="grid grid-cols-2 lg:grid-cols-4 xl:grid-cols-5 gap-2.5">
                            {Array.from({ length: 10 }).map((_, i) => (
                                <div key={i} className="rounded-lg overflow-hidden ring-1 ring-border bg-card">
                                    <div className="aspect-[4/5] w-full bg-muted/50 relative overflow-hidden">
                                        <div
                                            className="absolute inset-0 -translate-x-full animate-[shimmer_1.5s_infinite]"
                                            style={{ background: "linear-gradient(90deg, transparent, rgba(255,255,255,0.05), transparent)" }}
                                        />
                                    </div>
                                    <div className="px-2.5 py-2 space-y-1.5">
                                        <div className="h-3 w-4/5 rounded bg-muted/60" />
                                        <div className="h-2.5 w-3/5 rounded bg-muted/60" />
                                    </div>
                                </div>
                            ))}
                        </div>
                    ) : isError ? (
                        <div className="flex flex-col items-center justify-center p-12 text-center border border-destructive/20 border-dashed rounded-xl bg-destructive/5">
                            <p className="text-[13px] text-destructive font-medium">Couldn&apos;t load posts.</p>
                            <p className="text-[12px] text-muted-foreground mt-1">Check that your {isFacebook ? "Facebook Page" : "Instagram account"} is still connected.</p>
                        </div>
                    ) : filteredPosts.length === 0 ? (
                        <div className="flex flex-col items-center justify-center p-12 text-center border border-border border-dashed rounded-xl">
                            <p className="text-[13px] text-muted-foreground font-medium">No posts found.</p>
                        </div>
                    ) : (
                        <>
                            <div className="grid grid-cols-2 lg:grid-cols-4 xl:grid-cols-5 gap-2.5">
                                {filteredPosts.map((post, idx) => {
                                    const isSelected = selectedPost === post.id;
                                    const thumbUrl = post.thumbnail_url ?? post.media_url;

                                    return (
                                        <motion.button
                                            key={post.id}
                                            initial={{ opacity: 0, y: 10 }}
                                            animate={{ opacity: 1, y: 0 }}
                                            transition={{ delay: Math.min(idx * 0.03, 0.3) }}
                                            onClick={() => onSelect(post.id, flowName, thumbUrl ?? null, post.caption ?? "")}
                                            className={cn(
                                                "group relative rounded-lg overflow-hidden cursor-pointer text-left bg-card focus:outline-none focus-visible:ring-2 focus-visible:ring-ring/40",
                                                isSelected
                                                    ? "ring-2 ring-foreground ring-offset-2 ring-offset-background"
                                                    : "ring-1 ring-border hover:ring-foreground/30"
                                            )}
                                        >
                                            {/* Thumbnail — clean image. Two overlay treatments
                                                failed here in a row (round 2 strong scrim, then
                                                dark stat chips): creators burn text into arbitrary
                                                parts of the image, including the exact bottom
                                                band, so no overlay can ever fully win. NO text
                                                sits on the image anymore — caption + stats live
                                                in the solid card area below. The only things
                                                still on the image are icon-only badges (media
                                                type, selection check) on solid dark circles;
                                                they carry no text and cannot merge with
                                                burned-in text. */}
                                            <div className="aspect-[4/5] relative bg-muted w-full overflow-hidden">
                                                <PostThumb
                                                    src={thumbUrl}
                                                    alt="Post thumbnail"
                                                    className="absolute inset-0"
                                                    fallback={
                                                        <div className="w-full h-full flex items-center justify-center bg-muted">
                                                            <InstagramLogo className="w-6 h-6 text-muted-foreground/30" />
                                                        </div>
                                                    }
                                                />

                                                <div className="absolute top-2 right-2 w-6 h-6 rounded-full bg-black/55 flex items-center justify-center">
                                                    {post.type === "reel" ? <PlayCircle className="w-3 h-3 text-white" /> :
                                                     post.type === "carousel" ? <Stack className="w-3 h-3 text-white" /> :
                                                     <span className="w-2.5 h-2.5 bg-white rounded-[2px] opacity-80" />}
                                                </div>
                                            </div>

                                            {/* Caption + stats BELOW the thumbnail, on the solid
                                                card surface — nothing behind them can fight
                                                them. Caption keeps the round-2 truncation
                                                (70 chars + "…", full text on hover) and its
                                                2-line clamp; stats are plain muted text now,
                                                the dark chips died with the overlay. */}
                                            <div className="px-2.5 py-2 bg-card">
                                                <p
                                                    title={post.caption || undefined}
                                                    className="text-[11px] text-foreground font-medium line-clamp-2 leading-snug mb-1"
                                                >
                                                    {post.caption ? truncateWithEllipsis(post.caption, 70) : <span className="text-muted-foreground italic">No caption</span>}
                                                </p>
                                                <div className="flex items-center justify-between text-muted-foreground text-[10px] font-medium tabular-nums">
                                                    <span className="flex items-center gap-1"><Heart className="w-2.5 h-2.5" />{post.like_count.toLocaleString()}</span>
                                                    <span className="flex items-center gap-1"><ChatCircle className="w-2.5 h-2.5" />{post.comments_count.toLocaleString()}</span>
                                                    <span>{new Date(post.timestamp).toLocaleDateString("en-US", { month: "short", day: "numeric" })}</span>
                                                </div>
                                            </div>

                                            {isSelected && (
                                                <div className="absolute top-2 left-2 w-6 h-6 bg-foreground rounded-full flex items-center justify-center">
                                                    <svg className="w-3.5 h-3.5 text-background" fill="none" viewBox="0 0 24 24" stroke="currentColor">
                                                        <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={3} d="M5 13l4 4L19 7" />
                                                    </svg>
                                                </div>
                                            )}
                                        </motion.button>
                                    );
                                })}
                            </div>

                            {(hasMore || isFetchingNextPage) && (
                                <div className="flex justify-center mt-6">
                                    <button
                                        onClick={() => void fetchNextPage()}
                                        disabled={isFetchingNextPage}
                                        className="inline-flex items-center gap-2 h-8 px-4 text-[12px] font-medium border border-border hover:bg-muted rounded-lg transition-colors disabled:opacity-60"
                                    >
                                        {isFetchingNextPage ? "Loading…" : "Load more"}
                                    </button>
                                </div>
                            )}
                        </>
                    )}

                    {/* Paste a post link — the grid only lists posts this
                        account owns; a collab reel owned by the other
                        account (e.g. the newest reel) never appears there,
                        so its link resolves it directly instead. */}
                    {(!isFacebook && instagramAccountId) || (isFacebook && facebookPageId) ? (
                        <form onSubmit={handlePasteSubmit} className="mt-6 border border-border rounded-xl p-4">
                            <p className="text-[13px] font-medium">Post not in the list?</p>
                            <p className="text-[12px] text-muted-foreground mt-0.5">
                                {isFacebook
                                    ? "If your post does not appear in the list, paste its Facebook link — or its post ID — here."
                                    : "If your post (for example a collab reel) does not appear in the list, paste its Instagram link — or its numeric media ID — here."}
                            </p>
                            <div className="flex flex-col sm:flex-row gap-2 mt-3">
                                <input
                                    type="text"
                                    placeholder={isFacebook ? "https://www.facebook.com/<page>/posts/... or post ID" : "https://www.instagram.com/p/... or media ID"}
                                    value={pasteUrl}
                                    onChange={(e) => setPasteUrl(e.target.value)}
                                    className="flex-1 h-9 bg-muted/50 border border-border rounded-lg px-3 text-[13px] outline-none focus:border-foreground/30 transition-colors"
                                />
                                <button
                                    type="submit"
                                    disabled={pasteLoading || !pasteUrl.trim()}
                                    className="inline-flex items-center justify-center h-9 px-4 text-[12px] font-medium border border-border hover:border-foreground/25 rounded-lg transition-colors disabled:opacity-60"
                                >
                                    {pasteLoading ? "Loading…" : "Load post"}
                                </button>
                            </div>
                            {pasteError && (
                                <p className="text-[12px] text-destructive mt-2">{pasteError}</p>
                            )}
                        </form>
                    ) : null}
                </div>
            </div>
        </div>
    );
}
