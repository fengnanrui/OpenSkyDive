import unittest
from local_review import proposal, verdict
from review import decide, typography

class Review(unittest.TestCase):
    def test_format(self):
        self.assertTrue(typography('支持Android系统', '支持 Android 系统'))
        for a, b in [('访问', '付款'), ('`支持Android`', '`支持 Android`'),
                     ('```\n看API\n```', '```\n看 API\n```'), ('[看API](x)', '[看 API](x)')]:
            self.assertFalse(typography(a, b))

    def test_tree(self):
        base = {'README.md': ('100644', '原文API')}
        head = {'README.md': ('100644', '原文 API')}
        self.assertEqual(decide(base, head, 1, str), 'format')
        self.assertEqual(decide(base, head, 2, str), 'manual')
        for file, mode, content in [('.github/review.py','100644','code'),
                                    ('README.md','120000','symlink'), ('README.md','100644','abc\u202edef')]:
            self.assertEqual(decide(base, {**base, file: (mode,content)}, 1, str),'manual')
        head['Sources/Test.swift'] = ('100644','print(1)')
        self.assertEqual(decide(base,head,2,str),'review')

    def test_local(self):
        file = 'Ports/android/java/VoiceTurn.java'
        base = {file: ('100644', 'int limit = 3;')}
        def change(s):return proposal(base, {file: ('100644', s)}, 1, str)
        self.assertTrue(change('int limit = 4;')[1])
        self.assertFalse(change('Runtime.exec(cmd);')[1])
        self.assertIsNone(change('ghp_' + 'a'*30))
        self.assertTrue(verdict('{"clean":true,"low_risk":true,"review":"VoiceTurn test passed"}')[0])
        for reply in ['{}','{"clean":"true","low_risk":true,"review":"invalid verdict"}',
                      '{"clean":true,"low_risk":true,"review":"@everyone please review"}']:
            with self.assertRaises(ValueError):verdict(reply)

if __name__ == '__main__':
    unittest.main()
