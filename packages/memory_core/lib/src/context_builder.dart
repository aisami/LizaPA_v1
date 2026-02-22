import 'models.dart';
import 'retrieval.dart';
import 'package:sqlite3/sqlite3.dart';

class ContextBuilder {
  final Database db;
  ContextBuilder(this.db);

  // Build compact RAG context within a rough token budget.
  // tokenBudget is approximate; we limit bullets and chars.
  List<RetrievalItem> build({required String query, required List<double> queryEmbedding, List<String> subjects = const [], int tokenBudget = 600}) {
    final retriever = Retriever(db);
    final base = retriever.search(
      RetrievalParams(query: query, queryEmbedding: queryEmbedding, preferredSubjects: subjects, k: 40),
    );

    // Spaced rehearsal: ensure 1–3 Medium/Long items for current subjects
    final rehearsal = <RetrievalItem>[];
    for (final subj in subjects) {
      final rows = db.select("SELECT id, text, ts FROM mem_notes WHERE subject_id=? AND (period='mediumTerm' OR period='longTerm') ORDER BY ts DESC LIMIT 3", [subj]);
      for (final r in rows) {
        rehearsal.add(RetrievalItem(
          id: r['id'] as String,
          type: 'note',
          subject: subj,
          text: r['text'] as String,
          ts: DateTime.parse(r['ts'] as String),
          period: null,
          score: 0.95,
        ));
      }
    }

    // Merge and cap by approximate budget (each bullet ~25 tokens)
    final merged = <String, RetrievalItem>{};
    for (final it in [...rehearsal, ...base]) {
      merged.putIfAbsent(it.id, () => it);
    }
    final ranked = merged.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    final out = <RetrievalItem>[];
    int approx = 0;
    for (final it in ranked) {
      final cost = 25 + (it.text.length ~/ 16);
      if (approx + cost > tokenBudget) break;
      out.add(it);
      approx += cost;
      if (out.length >= 12) break;
    }
    return out;
  }
}
