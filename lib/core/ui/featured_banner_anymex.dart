import 'dart:async';

import 'package:flutter/material.dart';

import '../di/injector.dart';
import '../models/media_item.dart';
import '../profiles/viewer_profile.dart';
import '../theme/app_colors.dart';
import 'featured_hero.dart';
import 'native_cover_provider.dart';

/// AnymeX-style home top: a greeting ("Hey Sabo, was machen wir heute?")
/// and a swipeable card carousel — artwork card, title + score chip, an
/// info box (genres · year / episodes) with an arrow, and page dots.
class FeaturedBannerAnymex extends StatefulWidget {
  const FeaturedBannerAnymex({
    super.key,
    required this.items,
    required this.onInfo,
    required this.reading,
    this.meta,
    this.isActive = true,
  });

  final List<MediaItem> items;
  final void Function(MediaItem) onInfo;
  final bool reading;
  final Future<HeroMeta?> Function(MediaItem)? meta;
  final bool isActive;

  @override
  State<FeaturedBannerAnymex> createState() => _FeaturedBannerAnymexState();
}

class _FeaturedBannerAnymexState extends State<FeaturedBannerAnymex> {
  final PageController _pages = PageController(viewportFraction: 0.9);
  int _index = 0;
  Timer? _auto;

  @override
  void initState() {
    super.initState();
    _restartAuto();
  }

  @override
  void didUpdateWidget(covariant FeaturedBannerAnymex old) {
    super.didUpdateWidget(old);
    if (old.isActive != widget.isActive) _restartAuto();
  }

  void _restartAuto() {
    _auto?.cancel();
    if (!widget.isActive || widget.items.length < 2) return;
    _auto = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || !_pages.hasClients) return;
      final next = (_index + 1) % widget.items.length;
      _pages.animateToPage(
        next,
        duration: const Duration(milliseconds: 550),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _pages.dispose();
    super.dispose();
  }

  String _name() {
    try {
      final n = sl<ViewerProfileStore>().activeProfile.name.trim();
      return n.isEmpty ? 'du' : n;
    } catch (_) {
      return 'du';
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = heroTopReserve(MediaQuery.paddingOf(context).top);
    final items = widget.items;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text.rich(
              TextSpan(
                children: [
                  const TextSpan(text: 'Hey '),
                  TextSpan(
                    text: _name(),
                    style: TextStyle(color: AppColors.accent),
                  ),
                  const TextSpan(text: ', was machen wir heute?'),
                ],
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                height: 1.15,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              widget.reading
                  ? 'Finde deinen nächsten Manga, Manhwa oder Roman!'
                  : 'Finde deinen nächsten Anime, Film oder deine Serie!',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 15),
            ),
          ),
          if (items.isNotEmpty) ...[
            const SizedBox(height: 22),
            SizedBox(
              // Card scales with the screen instead of a fixed 372dp.
              height: (MediaQuery.sizeOf(context).width * 0.9 * 0.62 + 120)
                  .clamp(300.0, 420.0),
              child: PageView.builder(
                controller: _pages,
                itemCount: items.length,
                onPageChanged: (i) {
                  setState(() => _index = i);
                  _restartAuto();
                },
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: _card(items[i]),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < items.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i == _index
                          ? AppColors.accent
                          : AppColors.textTertiary.withValues(alpha: 0.35),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
          ],
        ],
      ),
    );
  }

  Widget _card(MediaItem m) {
    final art = (m.banner != null && m.banner!.isNotEmpty) ? m.banner! : m.cover;
    final score = m.score;
    return GestureDetector(
      onTap: () => widget.onInfo(m),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(28),
        ),
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: art == null || art.isEmpty
                    ? Container(color: AppColors.surface2)
                    : Image(
                        image: ResizeImage(
                          nativeCoverProvider(art, m.coverHeaders),
                          width: 900,
                          policy: ResizeImagePolicy.fit,
                        ),
                        fit: BoxFit.cover,
                        width: double.infinity,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) =>
                            Container(color: AppColors.surface2),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 6, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      m.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (score != null && score > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.star_rounded,
                            size: 18,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            (score / 10).toStringAsFixed(1),
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Container(
              margin: const EdgeInsets.fromLTRB(6, 0, 6, 6),
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(
                color: AppColors.surface2,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: widget.meta == null
                        ? _metaText(m, null)
                        : FutureBuilder<HeroMeta?>(
                            future: widget.meta!(m),
                            builder: (_, snap) => _metaText(m, snap.data),
                          ),
                  ),
                  Icon(
                    Icons.north_east_rounded,
                    color: AppColors.textSecondary,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaText(MediaItem m, HeroMeta? meta) {
    final genres = (meta?.genres.isNotEmpty ?? false) ? meta!.genres : m.genres;
    final parts = <String>[
      ...genres.take(3),
      if (meta?.year != null && meta!.year!.isNotEmpty) meta.year!,
      if ((meta?.episodeCount ?? 0) > 0)
        widget.reading
            ? '${meta!.episodeCount} Kapitel'
            : '${meta!.episodeCount} Folgen',
    ];
    return Text(
      parts.isEmpty ? 'Antippen für Details' : parts.join(' · '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
    );
  }
}
