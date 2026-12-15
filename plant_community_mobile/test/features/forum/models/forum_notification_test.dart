import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';

Map<String, dynamic> _row({Object? quotedPostId = 12, bool omit = false}) {
  return {
    'id': 5,
    'verb': 'quote',
    'actor': {
      'username': 'bob',
      'display_name': 'Bob B',
      'avatar': null,
      'trust_level': 2,
    },
    'topic': {
      'id': 10,
      'slug': 'sample-topic',
      'title': 'Sample topic',
      'board_id': 1,
      'board_slug': 'general',
    },
    'post_id': 30,
    if (!omit) 'quoted_post_id': quotedPostId,
    'created_at': '2026-01-01T00:00:00Z',
    'read_at': null,
  };
}

void main() {
  group('ForumNotification.quotedPostId (todo 342)', () {
    test('parses quoted_post_id alongside post_id — the quoting post to '
        'open, and the recipient\'s own post that was quoted', () {
      final n = ForumNotification.fromJson(_row());

      expect(n.verb, 'quote');
      expect(n.postId, 30);
      expect(n.quotedPostId, 12);
      expect(n.topic?.id, 10);
      expect(n.actor.name, 'Bob B');
      expect(n.isRead, isFalse);
    });

    test('absent or null quoted_post_id (every other verb) is null', () {
      expect(ForumNotification.fromJson(_row(omit: true)).quotedPostId, isNull);
      expect(
        ForumNotification.fromJson(_row(quotedPostId: null)).quotedPostId,
        isNull,
      );
    });

    test('asRead() preserves quotedPostId with the rest of the row', () {
      final read = ForumNotification.fromJson(_row()).asRead(DateTime(2026, 2));

      expect(read.isRead, isTrue);
      expect(read.readAt, DateTime(2026, 2));
      expect(read.id, 5);
      expect(read.verb, 'quote');
      expect(read.postId, 30);
      expect(read.quotedPostId, 12);
      expect(read.topic?.id, 10);
    });
  });

  group('ForumNotification.subjectTitle (2026-12-15)', () {
    test('a post_rejected row has no topic, no post and no actor, only the '
        'title captured before the delete', () {
      final n = ForumNotification.fromJson({
        'id': 9,
        'verb': 'post_rejected',
        'actor': null,
        'topic': null,
        'post_id': null,
        'quoted_post_id': null,
        'subject_title': 'Held topic',
        'created_at': '2026-12-15T00:00:00Z',
        'read_at': null,
      });

      expect(n.verb, 'post_rejected');
      expect(n.topic, isNull);
      expect(n.postId, isNull);
      expect(n.subjectTitle, 'Held topic');
      expect(n.asRead(DateTime(2026, 12, 16)).subjectTitle, 'Held topic');
    });

    test('an older backend that sends no subject_title reads as empty', () {
      expect(ForumNotification.fromJson(_row()).subjectTitle, '');
    });
  });
}
