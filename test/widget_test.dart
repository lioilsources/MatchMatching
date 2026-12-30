import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching/main.dart';

void main() {
  testWidgets('app builds and shows the control surface', (tester) async {
    await tester.pumpWidget(const MatchMatchingApp());
    expect(find.text('MatchMatching Playground'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(find.text('Host'), findsOneWidget);
    expect(find.text('Join'), findsOneWidget);
  });
}
