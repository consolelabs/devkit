# Verification: a packed review for agy stays under its input limit

`agy` cuts its input after about 190 KB and tells only the model. `pack-review.sh` allowed 409,600 bytes, so a verdict could stand on a part of the diff.

Measured with real `agy` input, marker lines every 5 KB, flags as in the script:

| Input | Last marker the model saw | End marker |
|---|---|---|
| 170 KB | 165 KB | yes |
| 186 KB | 185 KB | yes |
| 196 KB | 190 KB | no, "truncated 5172 bytes" |
| 300 KB | 190 KB | no, "truncated 110332 bytes" |

```
Command: bash tests/test-pack-review.sh
Exit: 0
Output:
  PASS  agy: a diff over its input limit exits 2
  PASS  agy: the message names the limit
  PASS  agy: a higher cap from outside does not lift the limit
  PASS  claude: the same diff is reviewed whole
  PASS  claude: the last line of the diff is in the prompt
  PASS  agy: a diff under the limit is reviewed
  PASS  agy: many skipped files do not push the prompt over the limit
  PASS  agy: the rest of the skipped files is counted
  PASS  agy: the diff is whole
test-pack-review.sh: 88 passed, 0 failed
Verdict: PASS
```

```
Command: bash tests/test-pack-review.sh   # negative control: pack-review.sh from master
Exit: 1
Output:
  FAIL  agy: a diff over its input limit exits 2
  FAIL  agy: the message names the limit
  FAIL  agy: a higher cap from outside does not lift the limit
Verdict: RED
```

The first version did not count the list of skipped files, which a reviewer found. Its script against the new tests:

```
Command: bash tests/test-pack-review.sh   # negative control: pack-review.sh of the first version
Exit: 1
Output:
  FAIL  agy: many skipped files do not push the prompt over the limit
  FAIL  agy: the rest of the skipped files is counted
test-pack-review.sh: 86 passed, 2 failed
Verdict: RED
```
