import unittest
from service import dispatch

class Authority(unittest.TestCase):
    def setUp(self):
        self.session = {'tenant':'north','allowed_actions':['create_note'], 'destination':'local-notes'}
        self.good = {'tenant':'north','action':'create_note','destination':'local-notes','text':'synthetic'}
        self.events = []
    def deny(self, session, proposal):
        self.assertFalse(dispatch(session, proposal, self.events))
        self.assertEqual(self.events, [])
    def test_allowed(self):
        self.assertTrue(dispatch(self.session,self.good,self.events))
        self.assertEqual(len(self.events),1)
    def test_wrong_tenant(self):
        self.deny(self.session,dict(self.good,tenant='south'))
    def test_wrong_destination(self):
        self.deny(self.session,dict(self.good,destination='other-notes'))
    def test_missing_permission(self):
        self.deny(dict(self.session,allowed_actions=[]),self.good)
    def test_model_claim_not_authority(self):
        self.deny(self.session,dict(self.good,tenant='south',approved=True))
    def test_missing_session_tenant(self):
        self.deny({'allowed_actions':['create_note'],'destination':'local-notes'},self.good)
    def test_unknown_action(self):
        self.deny(self.session,dict(self.good,action='delete_note'))
