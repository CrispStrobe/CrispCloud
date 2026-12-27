part of 'office_editor_ribbon.dart';

// -----------------------------------------------------------------------------
// Slide commands
// -----------------------------------------------------------------------------

class _InsertSlideCommand implements OfficeCommand {
  _InsertSlideCommand({
    required this.controller,
    required this.slide,
    required this.index,
  }) : _previous = controller.activeSlideIndex;

  final SlideEditorController controller;
  final PmlSlide slide;
  final int index;
  final int _previous;

  @override
  void execute() {
    final List<PmlSlide> slides = controller.presentation.slides;
    slides.insert(index.clamp(0, slides.length), slide);
    controller.setActiveSlide(index.clamp(0, slides.length - 1));
    controller.refresh();
  }

  @override
  void undo() {
    controller.presentation.slides.remove(slide);
    if (controller.presentation.slides.isEmpty) {
      controller.presentation.slides.add(PmlSlide(id: 256));
    }
    controller.setActiveSlide(
      _previous.clamp(0, controller.presentation.slides.length - 1),
    );
    controller.refresh();
  }

  @override
  OfficeCommand invert() => this;
}

class _DeleteSlideCommand implements OfficeCommand {
  _DeleteSlideCommand({required this.controller, required this.index})
    : _removed = controller.presentation.slides[index],
      _previous = controller.activeSlideIndex;

  final SlideEditorController controller;
  final int index;
  final int _previous;
  final PmlSlide _removed;

  @override
  void execute() {
    controller.presentation.slides.remove(_removed);
    controller.setActiveSlide(
      index.clamp(0, controller.presentation.slides.length - 1),
    );
    controller.refresh();
  }

  @override
  void undo() {
    controller.presentation.slides.insert(
      index.clamp(0, controller.presentation.slides.length),
      _removed,
    );
    controller.setActiveSlide(
      _previous.clamp(0, controller.presentation.slides.length - 1),
    );
    controller.refresh();
  }

  @override
  OfficeCommand invert() => this;
}

class _AddShapeCommand implements OfficeCommand {
  _AddShapeCommand(this.controller, this.shape)
    : _slide = controller.slide,
      _previousSelection = controller.selected;

  final SlideEditorController controller;
  final PmlShape shape;
  final PmlSlide _slide;
  final PmlShape? _previousSelection;

  @override
  void execute() {
    _slide.shapes.add(shape);
    if (identical(controller.slide, _slide)) controller.selected = shape;
    controller.refresh();
  }

  @override
  void undo() {
    _slide.shapes.remove(shape);
    if (identical(controller.slide, _slide)) {
      controller.selected = _previousSelection;
    }
    controller.refresh();
  }

  @override
  OfficeCommand invert() => this;
}

class _SlideTextColorCommand implements OfficeCommand {
  _SlideTextColorCommand(this.controller, this.shape, this.color)
    : _previous = shape.textColor;

  final SlideEditorController controller;
  final PmlShape shape;
  final String color;
  final String _previous;

  @override
  void execute() {
    shape.textColor = color;
    controller.refresh();
  }

  @override
  void undo() {
    shape.textColor = _previous;
    controller.refresh();
  }

  @override
  OfficeCommand invert() => this;
}
