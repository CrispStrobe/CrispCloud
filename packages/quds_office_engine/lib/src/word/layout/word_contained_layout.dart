part of 'word_layout.dart';

/// Side-wrap exclusions and occupied height for one cell slice.
class _CellPictureFlow {
  List<LaidOutBox> pictures = const [];
  double bottom = double.negativeInfinity;
  double firstParagraphPictureBottom = double.negativeInfinity;

  void add(LaidOutBox box, double below) {
    if (pictures.isEmpty) pictures = [];
    pictures.add(box);
    final pictureBottom = box.y + box.height + below;
    bottom = math.max(bottom, pictureBottom);
    if (box.visual?.picture.wrapOnlyFirstParagraph == true) {
      firstParagraphPictureBottom = math.max(
        firstParagraphPictureBottom,
        pictureBottom,
      );
    }
  }

  _CellPictureFlow copy() => _CellPictureFlow()
    ..pictures = pictures.isEmpty ? const [] : [...pictures]
    ..bottom = bottom
    ..firstParagraphPictureBottom = firstParagraphPictureBottom;
}

// Table cells and textboxes share a nonbreaking child layout. Measurement calls
// this same dispatcher with scratch buffers, so rich block height and visible
// placement cannot diverge. An anchored frame has children but consumes no flow
// height; opaque preserved content has no Quds rendering.
({double y, int nextParagraphIndex}) _layoutContainedBlock(
  WordLayoutEngine owner,
  WmlBlock block,
  WmlSection section,
  List<LaidOutPage> pages,
  List<LaidOutLine> lines,
  List<LaidOutBox> frames,
  int pageIndex,
  double y,
  int paragraphIndex, {
  required double originX,
  required double maxWidth,
  bool wrapText = true,
  bool fitText = false,
  _CellPictureFlow? cellPictures,
}) {
  if (owner._containedTableDepth > 64 || owner._containedMeasureDepth > 128) {
    throw const FormatException(
      'Word contained-block nesting exceeds the safe limit',
    );
  }
  if (block is! WmlParagraph && block is! WmlContentControlBlock) {
    y = math.max(y, cellPictures?.bottom ?? y);
  }
  var cursor = y;
  var nextParagraph = paragraphIndex;
  switch (block) {
    case WmlParagraph():
      if (owner._containedTableDepth > 0) {
        cursor = _placeCellParagraphPictures(
          owner,
          block,
          section,
          frames,
          paragraphIndex,
          y,
          originX,
          maxWidth,
          wrapText && !fitText ? cellPictures : null,
        );
      }
      cursor = owner
          ._layoutParagraph(
            block,
            section,
            pages,
            lines,
            frames,
            pageIndex,
            cursor,
            paragraphIndex,
            originX: originX,
            maxWidthOverride: maxWidth,
            allowBreak: false,
            wrapText: wrapText,
            fitText: fitText,
            cellWrapBoxes: wrapText && !fitText ? cellPictures?.pictures : null,
          )
          .y;
      nextParagraph++;
    case WmlVisual():
      final absolute =
          block.visual.picture.wrap == PictureWrap.behind ||
          block.visual.picture.wrap == PictureWrap.inFront;
      final deferred = owner._deferredContainedVisuals;
      if (absolute && deferred != null) {
        if (owner._containedMeasureDepth == 0) deferred[block] = y;
        break;
      }
      final physical = owner._containedPhysicalSection ?? section;
      final depth = math.max(1, owner._containedTableDepth);
      // Reserve all ancestor cell padding, nested-table flow gaps (6 + 4),
      // and this visual's flow gaps (8 + 10). Both real and temporary row
      // layouts use the same physical-page cap; model dimensions stay intact.
      final heightLimit =
          physical.contentHeight -
          18 -
          owner._containedVerticalInsets -
          10 * (depth - 1);
      if (!absolute && heightLimit <= 0) {
        throw UnsupportedError(
          'The page is too short for an inline picture at this table nesting depth.',
        );
      }
      cursor = owner
          ._layoutVisual(
            block.visual,
            section,
            pages,
            lines,
            frames,
            pageIndex,
            y,
            originX: originX,
            maxWidthOverride: maxWidth,
            maxHeightOverride: absolute ? null : heightLimit,
            allowBreak: false,
          )
          .y;
    case WmlTable():
      cursor = owner
          ._layoutTable(
            block,
            section,
            pages,
            lines,
            frames,
            pageIndex,
            y,
            paragraphIndex,
            originX: originX,
            maxWidthOverride: maxWidth,
            allowBreak: false,
          )
          .y;
      nextParagraph += WordLayoutEngine._tableParagraphCount(block);
    case WmlToc():
      cursor = owner
          ._layoutToc(
            block,
            section,
            pages,
            lines,
            frames,
            pageIndex,
            y,
            paragraphIndex,
            originX: originX,
            maxWidthOverride: maxWidth,
            allowBreak: false,
          )
          .y;
      nextParagraph += 1 + block.itemParagraphs.length;
    case WmlFrame():
      final deferred = owner._deferredContainedFrames;
      if (deferred != null) {
        if (owner._containedMeasureDepth == 0) {
          deferred[block] = (y: y, paragraphIndex: paragraphIndex);
        }
        nextParagraph += WordTree.paragraphs(block.blocks).length;
      } else {
        nextParagraph = owner._layoutFrameContents(
          block,
          section,
          pages,
          lines,
          frames,
          pageIndex,
          paragraphIndex,
        );
      }
    case WmlEquation():
      final omml = OmmlLayout.layout(block.math, fontSize: 14);
      frames.add(
        LaidOutBox(
          x: originX,
          y: y,
          width: math.min(maxWidth, omml.width),
          height: omml.height,
          fillColor: 'F7FBFF',
          strokeColor: '8FAADC',
          kind: LaidOutBoxKind.equation,
          equation: block,
          omml: omml,
        ),
      );
      cursor += omml.height + 4;
    case WmlContentControlBlock():
      for (final child in WordTree.visibleBlocks(block.blocks)) {
        final result = _layoutContainedBlock(
          owner,
          child,
          section,
          pages,
          lines,
          frames,
          pageIndex,
          cursor,
          nextParagraph,
          originX: originX,
          maxWidth: maxWidth,
          wrapText: wrapText,
          cellPictures: cellPictures,
        );
        cursor = result.y;
        nextParagraph = result.nextParagraphIndex;
      }
    case WmlOpaqueBlock():
      break;
  }
  return (y: cursor, nextParagraphIndex: nextParagraph);
}

double _placeCellParagraphPictures(
  WordLayoutEngine owner,
  WmlParagraph paragraph,
  WmlSection section,
  List<LaidOutBox> frames,
  int paragraphIndex,
  double y,
  double x,
  double width,
  _CellPictureFlow? cellPictures,
) {
  final before = paragraph.properties.spacingBefore;
  final openingY = y + before;
  final anchorY = math.max(
    openingY,
    cellPictures?.firstParagraphPictureBottom ?? openingY,
  );
  double? textY;
  for (final inline in paragraph.inlines.whereType<WmlRun>()) {
    final picture = inline.paragraphAnchoredPicture?.visual;
    if (picture == null || !picture.canAnchorInTableCell) continue;
    if (picture.picture.verticalReference ==
        PictureVerticalReference.paragraph) {
      frames.add(
        owner._visualBox(
          picture,
          x + picture.offsetX,
          anchorY + picture.offsetY,
          picture.width,
          picture.height,
          paragraphAnchor: true,
        )..paragraphIndex = paragraphIndex,
      );
      continue;
    }
    final physical = owner._containedPhysicalSection ?? section;
    // Keep an oversized drawing paintable in a tall-row slice. Reserve
    // room for cell padding, ancestor table gaps, and an opening line.
    final budget = math.max(
      1.0,
      physical.contentHeight -
          owner._containedVerticalInsets -
          10 * (owner._containedTableDepth - 1) -
          24,
    );
    final offset = math.min(picture.offsetY, budget - 1);
    final boxY = anchorY + offset;
    final boxWidth = math.min(picture.width, width);
    final below = picture.picture.wrapDistB
        .clamp(0.0, budget - offset - 1)
        .toDouble();
    final boxHeight = math.min(picture.height, budget - offset - below);
    final boxX = x + math.min(picture.offsetX, width - boxWidth);
    final box = owner._visualBox(
      picture,
      boxX,
      boxY,
      boxWidth,
      boxHeight,
      paragraphAnchor: true,
    )..paragraphIndex = paragraphIndex;
    frames.add(box);
    if (cellPictures != null && _wrapsPicture(picture)) {
      cellPictures.add(box, below);
    } else {
      textY = math.max(textY ?? anchorY, boxY + boxHeight + below);
    }
  }
  return textY == null && anchorY == openingY ? y : (textY ?? anchorY) - before;
}
