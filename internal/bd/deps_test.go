package bd

import (
	"reflect"
	"testing"
)

// TestDecodeIssuesCarriesDependencies pins the edges to bd list's own output.
func TestDecodeIssuesCarriesDependencies(t *testing.T) {
	got, err := decodeIssues([]byte(`[{"id":"a-2","dependencies":[
		{"issue_id":"a-2","depends_on_id":"a-1","type":"blocks","metadata":"{}"},
		{"issue_id":"a-2","depends_on_id":"a","type":"parent-child"}
	]},{"id":"a-3"}]`))
	if err != nil {
		t.Fatal(err)
	}
	want := []DepEdge{
		{IssueID: "a-2", DependsOnID: "a-1", Type: "blocks"},
		{IssueID: "a-2", DependsOnID: "a", Type: "parent-child"},
	}
	if len(got) != 2 || !reflect.DeepEqual(got[0].Dependencies, want) || got[1].Dependencies != nil {
		t.Errorf("got %+v, want the first issue to carry %+v", got, want)
	}
}
