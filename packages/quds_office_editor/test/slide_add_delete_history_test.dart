import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  SlideEditorController deck() {
    final controller = SlideEditorController(
      presentation: PmlPresentation(
        slides: [for (var id = 256; id < 260; id++) PmlSlide(id: id)],
        sections: [
          PmlSection(name: 'One', startIndex: 0),
          PmlSection(name: 'Two', startIndex: 2),
        ],
      ),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  List<int> ids(SlideEditorController controller) => [
    for (final slide in controller.presentation.slides) slide.id,
  ];
  List<int> starts(SlideEditorController controller) => [
    for (final section in controller.presentation.sections) section.startIndex,
  ];

  test('a deleted slide comes back in its place', () {
    final controller = deck()..setActiveSlide(1);
    controller.deleteSlide(1);
    expect(ids(controller), [256, 258, 259]);
    expect(starts(controller), [0, 1]);
    expect(controller.activeSlideIndex, 1);
    controller.undo();
    expect(ids(controller), [256, 257, 258, 259]);
    expect(starts(controller), [0, 2]);
    expect(controller.activeSlideIndex, 1);
    controller.redo();
    expect(ids(controller), [256, 258, 259]);
    controller
      ..deleteSlide(2)
      ..deleteSlide(1)
      ..deleteSlide(0);
    // The last one stays.
    expect(ids(controller), [256]);
  });

  test('a new slide is behind the active one and in its section', () {
    final controller = deck()..setActiveSlide(1);
    controller.addSlide(shapes: [PmlShape(id: 2, name: 'Title')]);
    expect(ids(controller), [256, 257, 260, 258, 259]);
    expect(starts(controller), [0, 3]);
    expect(controller.activeSlideIndex, 2);
    controller.undo();
    expect(ids(controller), [256, 257, 258, 259]);
    expect(starts(controller), [0, 2]);
    controller.duplicateSlide(1);
    expect(starts(controller), [0, 3]);
  });

  test('an added shape has its own number and can be undone', () {
    final controller = deck();
    final first = PmlShape(id: 0, name: 'a');
    final second = PmlShape(id: 0, name: 'b');
    controller
      ..addShape(first)
      ..addShape(second);
    expect({first.id, second.id}.length, 2);
    expect(first.id, greaterThan(1));
    expect(controller.selected, second);
    controller
      ..setActiveSlide(2)
      ..undo();
    // Shows where something changed.
    expect(controller.activeSlideIndex, 0);
    expect(controller.slide.shapes, [first]);
    expect(controller.isDirty, isTrue);
  });
}
