import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/ui/library_card_picker.dart';

void main() {
  testWidgets('a card is found by search among thousands', (tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => picked = await pickLibraryCard(context, [
              for (var i = 0; i < 3000; i++)
                (id: 'id$i', title: 'Книга $i', details: 'Автор ${i % 7}'),
            ]),
            child: const Text('Открыть'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile).evaluate().length, lessThan(40));
    await tester.enterText(find.byType(TextField), 'книга 2718');
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.text('Книга 2718'));
    await tester.pumpAndSettle();
    expect(picked, 'id2718');
  });
}
