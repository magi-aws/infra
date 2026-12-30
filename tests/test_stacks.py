"""The Stacks workflow, its script and its AWS permissions, checked without AWS."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from cfnlint.decode import decode
import yaml

ROOT = Path(__file__).resolve().parents[1]
FAKE = r'''#!/usr/bin/env python3
import json, os, sys
root, args = os.environ["FAKE"], sys.argv[1:]
open(root + "/calls", "a").write(json.dumps(args) + "\n")
state = open(root + "/state").read()
command = " ".join(args[:3])
def query(text): return any(text in a for a in args)
if args[1] == "describe-stacks":
    if not state: sys.exit(255)
    print(json.dumps(["Kept", "Removed"]) if query("Parameters") else state)
elif args[1] == "get-template-summary": print(json.dumps(["Kept", "Added"]))
elif args[1] == "create-change-set":
    if not state: open(root + "/state", "w").write("REVIEW_IN_PROGRESS")
elif "change-set-create-complete" in command: sys.exit(255 if os.environ.get("SAME") or os.environ.get("BROKEN") else 0)
elif args[1] == "describe-change-set":
    if query("StatusReason"): print("The submitted information didn't contain changes." if os.environ.get("SAME") else "Access denied")
    else: print(json.dumps([dict(Action="Modify", LogicalResourceId="Pool", ResourceType="AWS::Cognito::UserPool", Replacement="False")]))
elif args[1] == "execute-change-set": open(root + "/state", "w").write(os.environ.get("RESULT", "UPDATE_COMPLETE"))
'''


class StackTests(unittest.TestCase):
    def run_script(self, *args, state='UPDATE_COMPLETE', **env):
        with tempfile.TemporaryDirectory() as root:
            Path(root, 'aws').write_text(FAKE)
            Path(root, 'aws').chmod(0o755)
            Path(root, 'state').write_text(state)
            Path(root, 'calls').touch()
            done = subprocess.run([ROOT / 'ci/stack.sh', *args], capture_output=True, text=True, timeout=30, env={
                **os.environ, 'PATH': root + ':' + os.environ['PATH'], 'FAKE': root, 'POLL_SECONDS': '0',
                'STACKS_BUILDER_ARN': 'arn:aws:iam::111122223333:role/builder', 'GITHUB_STEP_SUMMARY': '/dev/null', **env})
            calls = [json.loads(line) for line in Path(root, 'calls').read_text().splitlines()]
        return done, calls, [call[1] for call in calls]

    def test_preview_never_applies(self):
        done, calls, names = self.run_script('preview', 'magi-identity')
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertIn('| Modify | Pool |', done.stdout)
        self.assertIn('delete-change-set', names)
        self.assertNotIn('execute-change-set', names)
        self.assertNotIn('delete-stack', names)
        create = next(call for call in calls if call[1] == 'create-change-set')
        self.assertEqual([{'ParameterKey': 'Kept', 'UsePreviousValue': True}], json.loads(create[create.index('--parameters') + 1]))
        done, calls, names = self.run_script('preview', 'magi-identity', state='')
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertIn('CREATE', next(call for call in calls if call[1] == 'create-change-set'))
        self.assertIn('delete-stack', names)

    def test_apply(self):
        for env, code, executed in [({}, 0, True), ({'SAME': '1'}, 0, False), ({'BROKEN': '1'}, 1, False),
                                    ({'RESULT': 'UPDATE_ROLLBACK_COMPLETE'}, 1, True)]:
            with self.subTest(env=env):
                done, _, names = self.run_script('apply', 'magi-identity', **env)
                self.assertEqual(code, done.returncode, done.stderr)
                self.assertEqual(executed, 'execute-change-set' in names)

    def test_delete_needs_the_typed_name(self):
        for args in [('magi-identity',), ('magi-identity', 'yes'), ('other', 'other')]:
            done, calls, _ = self.run_script('delete', *args)
            self.assertEqual((2, []), (done.returncode, calls))
        done, _, names = self.run_script('delete', 'magi-identity', 'magi-identity')
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertIn('delete-stack', names)

    def test_workflow_lists_every_stack(self):
        flow = yaml.load((ROOT / '.github/workflows/stacks.yml').read_text(), Loader=yaml.BaseLoader)
        inputs = flow['on']['workflow_dispatch']['inputs']
        self.assertEqual(sorted(path.stem for path in (ROOT / 'stacks').glob('*.yml')), sorted(inputs['stack']['options']))
        self.assertEqual(['workflow_dispatch'], list(flow['on']))
        self.assertEqual('preview', inputs['action']['default'])
        self.assertIn("refs/heads/main", flow['jobs']['verify']['if'])
        self.assertEqual('aws', flow['jobs']['run']['environment'])
        self.assertNotIn('${{', flow['jobs']['run']['steps'][-1]['run'])

    def test_runner_cannot_reach_beyond_magi_stacks(self):
        roles, errors = decode(str(ROOT / 'aws/github-stacks.yml'))
        self.assertFalse(errors)
        runner, builder = (roles['Resources'][name]['Properties'] for name in ('RunnerRole', 'BuilderRole'))
        trust, = runner['AssumeRolePolicyDocument']['Statement']
        self.assertEqual({'Fn::Sub': 'repo:${Repository}:environment:aws'},
                         trust['Condition']['StringEquals']['token.actions.githubusercontent.com:sub'])
        for row in runner['Policies'][0]['PolicyDocument']['Statement']:
            actions = row['Action'] if isinstance(row['Action'], list) else [row['Action']]
            self.assertTrue(all(a.startswith('cloudformation:') or a == 'iam:PassRole' for a in actions))
            if row['Resource'] == '*':
                self.assertEqual({'cloudformation:ValidateTemplate', 'cloudformation:GetTemplateSummary'}, set(actions))
        self.assertNotIn('iam:', json.dumps(builder['Policies']))

    def test_public_sign_in(self):
        stack, errors = decode(str(ROOT / 'stacks/magi-identity.yml'))
        self.assertFalse(errors)
        pool, client = stack['Resources']['Pool'], stack['Resources']['BrowserClient']['Properties']
        self.assertEqual(('Retain', 'ACTIVE'), (pool['DeletionPolicy'], pool['Properties']['DeletionProtection']))
        self.assertIs(False, client['GenerateSecret'])
        self.assertEqual(['code'], client['AllowedOAuthFlows'])
        self.assertTrue(stack['Parameters']['GoogleClientSecret']['NoEcho'])


if __name__ == '__main__':
    unittest.main()
