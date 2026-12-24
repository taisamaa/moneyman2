/// What to call an account's type on screen. The stored value is whatever the account was made with ("Checking Acc" is the name
/// checking accounts have always had in the database and on the wire), so it is only mapped here, for display.
String accountTypeLabel(String? type) {
  switch (type) {
    case 'Checking Acc':
      return 'Checking';
    case null:
      return '';
    default:
      return type;
  }
}
