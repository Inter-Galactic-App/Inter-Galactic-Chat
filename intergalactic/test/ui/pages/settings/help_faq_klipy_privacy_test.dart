import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/ui/pages/settings/categories/help/help_faq_page.dart';

void main() {
  Iterable<FaqEntry> privacyEntries() =>
      faqEntries.where((entry) => entry.section.label == 'Privacy');

  String privacyCopy() => privacyEntries()
      .expand((entry) => [entry.question, entry.summary, ...entry.answer])
      .join(' ')
      .toLowerCase();

  test('the existing FAQ keeps its GIF feature answer', () {
    expect(
      faqEntries.where((entry) => entry.question == 'How do I enable GIFs?'),
      hasLength(1),
    );
  });

  test('Privacy has the two provider-contact answers', () {
    expect(privacyEntries(), hasLength(2));
    expect(privacyCopy(), contains('klipy'));
  });

  test('FAQ separates consent, defaults and provider availability', () {
    final copy = privacyCopy();
    expect(copy, contains('separate'));
    expect(copy, contains('off by default'));
    expect(copy, contains('do not turn it on'));
    expect(copy, contains('unavailable provider'));
  });

  test('FAQ explains direct requests outside room encryption', () {
    final copy = privacyCopy();
    expect(copy, contains('network address'));
    expect(copy, contains('viewing time'));
    expect(copy, contains('not a direct request'));
    expect(copy, contains('search text'));
  });

  test('FAQ distinguishes linked media, off-state and browser contact', () {
    final copy = privacyCopy();
    expect(copy, contains('plain links'));
    expect(copy, contains('without automatically loading or unfurling'));
    expect(copy, contains('browser'));
    expect(copy, contains('not matrix copies'));
    expect(copy, contains('ordinary matrix media'));
  });

  test('Privacy answers participate in the real settings search index', () {
    final answers = privacyEntries().toList();
    expect(answers, isNotEmpty);
    for (final entry in answers) {
      final indexed = faqSearchEntries.singleWhere(
        (item) => item.title == entry.question,
      );
      expect(indexed.section, 'Privacy');
      expect(indexed.description, entry.summary);
      expect(indexed.keywords, contains('klipy'));
    }
  });

  testWidgets('the existing FAQ page renders Privacy without a new route', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: HelpFaqPage())),
      ),
    );
    expect(find.text('Privacy'), findsOneWidget);
    for (final entry in privacyEntries()) {
      expect(find.text(entry.question), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
