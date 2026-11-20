package store

import (
	"fmt"
	"slices"
	"testing"
)

func fps(prefix string, n int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = fmt.Sprintf("%s%02d", prefix, i)
	}
	return out
}

func sameSet(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for _, w := range a {
		if !slices.Contains(b, w) {
			return false
		}
	}
	return true
}

func wantList(t *testing.T, name string, got, want []string) {
	t.Helper()
	if !sameSet(got, want) {
		t.Errorf("%s = %v, want %v", name, got, want)
	}
}

func TestRecordObserveMovesMissingToUnverified(t *testing.T) {
	r := BackupRecord{BackedUp: []string{"a", "b", "s"}, Superseded: []string{"s"}}
	r.Observe([]string{"b"})
	wantList(t, "backedUp", r.BackedUp, []string{"b"})
	wantList(t, "unverified", r.Unverified, []string{"a"})
	wantList(t, "superseded", r.Superseded, []string{"s"})
	wantList(t, "retired", r.Retired, nil)
	wantList(t, "undecided", r.Undecided, nil)
	if r.CleanupOwed {
		t.Error("observing a missing wrap must not owe a cleanup")
	}
}

func TestRecordUnverifiedDoNotBelong(t *testing.T) {
	r := BackupRecord{BackedUp: []string{"a"}}
	r.Observe([]string{"b"})
	if r.Belongs([]string{"a"}, []string{"b"}) {
		t.Error("a file carrying only an unverified wrap must not belong")
	}
	if r.IsUndecided([]string{"a"}, []string{"b"}) || r.IsCleanupTarget([]string{"a"}, []string{"b"}) {
		t.Error("an unverified wrap is neither undecided nor a cleanup target")
	}
}

func TestRecordRetireOwnRotation(t *testing.T) {
	r := BackupRecord{BackedUp: []string{"a"}}
	r.Observe([]string{"a"})
	r.Retire([]string{"a"}, []string{"b"})
	r.Observe([]string{"b"})
	wantList(t, "retired", r.Retired, []string{"a"})
	wantList(t, "backedUp", r.BackedUp, nil)
	wantList(t, "unverified", r.Unverified, nil)
	if !r.CleanupOwed {
		t.Error("an own rotation must owe a cleanup")
	}
	if !r.Belongs([]string{"a"}, []string{"b"}) || !r.IsCleanupTarget([]string{"a"}, []string{"b"}) {
		t.Error("a file carrying the removed wrap must belong and be a cleanup target")
	}
}

func TestRecordRetireWithoutRecord(t *testing.T) {
	var r BackupRecord
	r.Observe([]string{"a"})
	r.Retire([]string{"a"}, []string{"b"})
	wantList(t, "retired", r.Retired, []string{"a"})
	if !r.CleanupOwed {
		t.Error("a rotation on an empty record must owe a cleanup")
	}
	if !r.IsCleanupTarget([]string{"a"}, []string{"b"}) {
		t.Error("a file carrying the removed wrap must be a cleanup target")
	}
}

func TestRecordRetireTakesSuperseded(t *testing.T) {
	r := BackupRecord{Superseded: []string{"s"}}
	r.Retire([]string{"a"}, []string{"b"})
	wantList(t, "retired", r.Retired, []string{"a", "s"})
	wantList(t, "superseded", r.Superseded, nil)
	if !r.IsCleanupTarget([]string{"s"}, []string{"b"}) {
		t.Error("a file carrying only a superseded wrap must be a cleanup target after an own rotation")
	}
}

func TestRecordRetireKeepsUndecided(t *testing.T) {
	r := BackupRecord{Undecided: []string{"u"}, UndecidedFiles: 2, UndecidedReported: true}
	r.Retire([]string{"a"}, []string{"b"})
	wantList(t, "retired", r.Retired, []string{"a"})
	wantList(t, "undecided", r.Undecided, []string{"u"})
	if r.UndecidedFiles != 2 || !r.UndecidedReported {
		t.Errorf("undecided count %d reported %v, want 2 true", r.UndecidedFiles, r.UndecidedReported)
	}
	if r.IsCleanupTarget([]string{"u"}, []string{"b"}) {
		t.Error("an undecided file must not be a cleanup target")
	}
}

func TestRecordRotationKeyTestWraps(t *testing.T) {
	cases := []struct {
		name     string
		r        BackupRecord
		rotation []string
		keyTest  []string
	}{
		{"empty", BackupRecord{}, nil, nil},
		{"unverified alone", BackupRecord{Unverified: []string{"u"}}, []string{"u"}, []string{"u"}},
		{"superseded alone", BackupRecord{Superseded: []string{"s"}}, []string{"s"}, nil},
		{"both", BackupRecord{Unverified: []string{"u"}, Superseded: []string{"s"}}, []string{"u", "s"}, []string{"u", "s"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			wantList(t, "rotation key test wraps", c.r.RotationKeyTestWraps(), c.rotation)
			wantList(t, "key test wraps", c.r.KeyTestWraps(), c.keyTest)
		})
	}
}

func TestRecordKeyTestUnreadable(t *testing.T) {
	t.Run("with unverified", func(t *testing.T) {
		r := BackupRecord{Unverified: []string{"u"}, Superseded: []string{"s"}, UndecidedReported: true}
		r.KeyTested(KeyUnreadable)
		wantList(t, "undecided", r.Undecided, []string{"u", "s"})
		wantList(t, "superseded", r.Superseded, nil)
		wantList(t, "unverified", r.Unverified, nil)
		if r.UndecidedReported {
			t.Error("new undecided wraps must be reported")
		}
		r.Retire([]string{"a"}, []string{"b"})
		wantList(t, "retired", r.Retired, []string{"a"})
	})
	t.Run("without unverified", func(t *testing.T) {
		r := BackupRecord{Superseded: []string{"s"}}
		r.KeyTested(KeyUnreadable)
		wantList(t, "superseded", r.Superseded, []string{"s"})
		wantList(t, "undecided", r.Undecided, nil)
		r.Retire([]string{"a"}, []string{"b"})
		wantList(t, "retired", r.Retired, []string{"a", "s"})
	})
}

func TestRecordSupersedeOwnRemoval(t *testing.T) {
	r := BackupRecord{BackedUp: []string{"a", "b"}}
	r.Observe([]string{"a", "b"})
	r.Supersede([]string{"a"}, []string{"b"})
	r.Observe([]string{"b"})
	wantList(t, "superseded", r.Superseded, []string{"a"})
	wantList(t, "backedUp", r.BackedUp, []string{"b"})
	wantList(t, "unverified", r.Unverified, nil)
	wantList(t, "retired", r.Retired, nil)
	if r.CleanupOwed {
		t.Error("removing a wrap without a key change must not owe a cleanup")
	}
}

func TestRecordSupersededStillBelong(t *testing.T) {
	r := BackupRecord{Superseded: []string{"s"}}
	if !r.Belongs([]string{"s"}, []string{"b"}) {
		t.Error("a file carrying a superseded wrap must belong")
	}
	if r.IsUndecided([]string{"s"}, []string{"b"}) {
		t.Error("a file carrying a superseded wrap is not undecided")
	}
}

func TestRecordSupersededNeverCleanupTarget(t *testing.T) {
	r := BackupRecord{Superseded: []string{"s"}, Retired: []string{"x"}, CleanupOwed: true}
	if r.IsCleanupTarget([]string{"s"}, []string{"b"}) {
		t.Error("a file carrying only a superseded wrap must not be a cleanup target")
	}
}

func TestRecordCleanupSparesFilesWithCurrentWrap(t *testing.T) {
	r := BackupRecord{Retired: []string{"x"}, CleanupOwed: true}
	if !r.IsCleanupTarget([]string{"x"}, []string{"b"}) {
		t.Fatal("a file carrying only a retired wrap must be a cleanup target")
	}
	if r.IsCleanupTarget([]string{"x", "b"}, []string{"b"}) {
		t.Error("a file that also carries a current wrap must be spared")
	}
}

func TestRecordKeyTestOpensSupersedes(t *testing.T) {
	r := BackupRecord{Unverified: []string{"u"}, Superseded: []string{"s"}}
	r.KeyTested(KeyOpens)
	wantList(t, "superseded", r.Superseded, []string{"s", "u"})
	wantList(t, "unverified", r.Unverified, nil)
	wantList(t, "undecided", r.Undecided, nil)
	if !r.Belongs([]string{"u"}, []string{"b"}) {
		t.Error("a wrap whose file opens with the vault key must belong")
	}
}

func TestRecordKeyTestDiffersMakesUndecided(t *testing.T) {
	r := BackupRecord{Unverified: []string{"u"}, Superseded: []string{"s"}, UndecidedReported: true}
	r.KeyTested(KeyDiffers)
	wantList(t, "undecided", r.Undecided, []string{"u", "s"})
	wantList(t, "superseded", r.Superseded, nil)
	wantList(t, "unverified", r.Unverified, nil)
	if r.UndecidedReported {
		t.Error("new undecided wraps must be reported")
	}
	if r.Belongs([]string{"s"}, []string{"b"}) || !r.IsUndecided([]string{"s"}, []string{"b"}) {
		t.Error("a file carrying a formerly superseded wrap must wait for the person")
	}
}

func TestRecordKeyTestNoFileDropsUnverified(t *testing.T) {
	r := BackupRecord{Unverified: []string{"u"}, Superseded: []string{"s"}}
	r.KeyTested(KeyNotRun)
	wantList(t, "unverified after no test", r.Unverified, []string{"u"})
	r.KeyTested(KeyNoFile)
	wantList(t, "unverified", r.Unverified, nil)
	wantList(t, "undecided", r.Undecided, nil)
	wantList(t, "superseded", r.Superseded, []string{"s"})
	if r.Belongs([]string{"u"}, []string{"b"}) || r.IsUndecided([]string{"u"}, []string{"b"}) {
		t.Error("a dropped wrap must neither belong nor be undecided")
	}
}

func TestRecordUndecidedDoNotBelong(t *testing.T) {
	r := BackupRecord{Undecided: []string{"u"}}
	if r.Belongs([]string{"u"}, []string{"b"}) {
		t.Error("a file carrying only an undecided wrap must not belong")
	}
	if !r.IsUndecided([]string{"u"}, []string{"b"}) {
		t.Error("a file carrying an undecided wrap must be undecided")
	}
	if r.IsUndecided([]string{"u", "b"}, []string{"b"}) {
		t.Error("a file that also carries a current wrap belongs")
	}
	if r.IsCleanupTarget([]string{"u"}, []string{"b"}) {
		t.Error("an undecided file must not be a cleanup target")
	}
}

func TestRecordDeleteUndecidedRetiresAndOwes(t *testing.T) {
	r := BackupRecord{Undecided: []string{"u"}, UndecidedFiles: 3, UndecidedReported: true}
	r.DeleteUndecided()
	wantList(t, "retired", r.Retired, []string{"u"})
	wantList(t, "undecided", r.Undecided, nil)
	if !r.CleanupOwed || r.UndecidedFiles != 0 || r.UndecidedReported {
		t.Errorf("owed %v files %d reported %v, want true 0 false", r.CleanupOwed, r.UndecidedFiles, r.UndecidedReported)
	}
	if !r.IsCleanupTarget([]string{"u"}, []string{"b"}) {
		t.Error("a file the person chose to delete must be a cleanup target")
	}

	var empty BackupRecord
	empty.DeleteUndecided()
	if empty.CleanupOwed || len(empty.Retired) != 0 {
		t.Error("deleting nothing must not owe a cleanup")
	}
}

func TestRecordKeepUndecidedForgetsWraps(t *testing.T) {
	r := BackupRecord{Undecided: []string{"u"}, UndecidedFiles: 3, UndecidedReported: true}
	r.KeepUndecided()
	wantList(t, "undecided", r.Undecided, nil)
	wantList(t, "retired", r.Retired, nil)
	if r.CleanupOwed || r.UndecidedFiles != 0 || r.UndecidedReported {
		t.Errorf("owed %v files %d reported %v, want false 0 false", r.CleanupOwed, r.UndecidedFiles, r.UndecidedReported)
	}
	if r.Belongs([]string{"u"}, []string{"b"}) || r.IsUndecided([]string{"u"}, []string{"b"}) || r.IsCleanupTarget([]string{"u"}, []string{"b"}) {
		t.Error("a kept file must be left alone")
	}
}

func TestRecordCountedZeroDropsUndecided(t *testing.T) {
	r := BackupRecord{Undecided: []string{"u"}, UndecidedReported: true}
	r.Counted(2)
	wantList(t, "undecided", r.Undecided, []string{"u"})
	if r.UndecidedFiles != 2 || !r.UndecidedReported {
		t.Errorf("files %d reported %v, want 2 true", r.UndecidedFiles, r.UndecidedReported)
	}
	r.Counted(0)
	wantList(t, "undecided", r.Undecided, nil)
	if r.UndecidedFiles != 0 || r.UndecidedReported {
		t.Errorf("files %d reported %v, want 0 false", r.UndecidedFiles, r.UndecidedReported)
	}
}

func TestRecordReportsOnce(t *testing.T) {
	r := BackupRecord{Unverified: []string{"u"}}
	r.KeyTested(KeyDiffers)
	r.Counted(2)
	if !r.NeedsReport() {
		t.Fatal("new undecided backups must be reported")
	}
	r.MarkReported()
	r.Counted(2)
	if r.NeedsReport() {
		t.Error("undecided backups already reported must not be reported again")
	}
	r.Unverified = []string{"v"}
	r.KeyTested(KeyDiffers)
	r.Counted(3)
	if !r.NeedsReport() {
		t.Error("a newly undecided wrap must be reported again")
	}
}

func TestRecordRebaselineKeepsRetiredAndUndecided(t *testing.T) {
	r := BackupRecord{
		BackedUp: []string{"a"}, Superseded: []string{"s"}, Unverified: []string{"v"},
		Retired: []string{"x"}, CleanupOwed: true,
		Undecided: []string{"u"}, UndecidedFiles: 2, UndecidedReported: true,
		VaultSHA256: "digest",
	}
	r.Rebaseline([]string{"c"})
	wantList(t, "backedUp", r.BackedUp, nil)
	wantList(t, "superseded", r.Superseded, nil)
	wantList(t, "unverified", r.Unverified, nil)
	wantList(t, "retired", r.Retired, []string{"x"})
	wantList(t, "undecided", r.Undecided, []string{"u"})
	if !r.CleanupOwed || r.UndecidedFiles != 2 || !r.UndecidedReported || r.VaultSHA256 != "" {
		t.Errorf("owed %v files %d reported %v digest %q, want true 2 true empty", r.CleanupOwed, r.UndecidedFiles, r.UndecidedReported, r.VaultSHA256)
	}
}

func TestRecordReturningWrapLeavesEveryList(t *testing.T) {
	lists := map[string]func(*BackupRecord) *[]string{
		"superseded": func(r *BackupRecord) *[]string { return &r.Superseded },
		"retired":    func(r *BackupRecord) *[]string { return &r.Retired },
		"unverified": func(r *BackupRecord) *[]string { return &r.Unverified },
		"undecided":  func(r *BackupRecord) *[]string { return &r.Undecided },
	}
	for name, list := range lists {
		t.Run(name, func(t *testing.T) {
			ops := map[string]func(*BackupRecord){
				"observe":    func(r *BackupRecord) { r.Observe([]string{"w"}) },
				"supersede":  func(r *BackupRecord) { r.Supersede([]string{"a"}, []string{"w"}) },
				"retire":     func(r *BackupRecord) { r.Retire([]string{"a"}, []string{"w"}) },
				"rebaseline": func(r *BackupRecord) { r.Rebaseline([]string{"w"}) },
				"backed":     func(r *BackupRecord) { r.Backed([]string{"w"}, "digest") },
			}
			for opName, op := range ops {
				var r BackupRecord
				*list(&r) = []string{"w", "k"}
				op(&r)
				for other, get := range lists {
					if slices.Contains(*get(&r), "w") {
						t.Errorf("%s: the current wrap stayed in %s", opName, other)
					}
				}
			}
		})
	}
}

func TestRecordCleanedClearsOwedOnlyWhenCovered(t *testing.T) {
	r := BackupRecord{Retired: []string{"x", "y"}, CleanupOwed: true}
	r.Cleaned(nil)
	if !r.CleanupOwed {
		t.Fatal("a cleanup that covered nothing must stay owed")
	}
	r.Cleaned([]string{"x"})
	if !r.CleanupOwed {
		t.Fatal("a cleanup that missed a retired wrap must stay owed")
	}
	r.Cleaned([]string{"x", "y"})
	if r.CleanupOwed {
		t.Error("a cleanup that covered every retired wrap must clear the debt")
	}
}

func TestRecordCapsKeepOwedAndUndecided(t *testing.T) {
	var r BackupRecord
	r.Supersede(fps("s", 40), nil)
	if want := fps("s", 40)[8:]; !slices.Equal(r.Superseded, want) {
		t.Errorf("superseded = %v, want the last 32", r.Superseded)
	}

	r = BackupRecord{BackedUp: fps("v", 70)}
	r.Observe(nil)
	if want := fps("v", 70)[6:]; !slices.Equal(r.Unverified, want) {
		t.Errorf("unverified = %v, want the last 64", r.Unverified)
	}

	r = BackupRecord{}
	r.Retire(fps("r", 40), nil)
	if len(r.Retired) != 40 {
		t.Fatalf("retired kept %d while a cleanup is owed, want 40", len(r.Retired))
	}
	r.Cleaned(fps("r", 40))
	if want := fps("r", 40)[8:]; !slices.Equal(r.Retired, want) {
		t.Errorf("retired after cleanup = %v, want the last 32", r.Retired)
	}

	r = BackupRecord{Unverified: fps("u", 64), Superseded: fps("s", 32)}
	r.KeyTested(KeyDiffers)
	r.Counted(5)
	r.Supersede([]string{"x"}, nil)
	r.Observe(nil)
	if len(r.Undecided) != 96 {
		t.Errorf("undecided kept %d, want 96", len(r.Undecided))
	}
}
