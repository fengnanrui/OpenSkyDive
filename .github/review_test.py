import unittest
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

if __name__ == '__main__':
    unittest.main()
